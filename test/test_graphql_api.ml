(** GraphQL API Stage 1 contract tests
    (RFC a-client-asks-by-name-and-the-shape-is-written-once §5). *)

module Graphql_api = Masc.Graphql_api
module Graphql_node_ref = Masc.Graphql_node_ref
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate
module Keeper_cost_view = Masc.Keeper_cost_view
module Runtime_probe_view = Masc.Runtime_probe_view

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_api_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      end else
        Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Graphql_api.invalidate_planning_cache ~base_path ();
      Graphql_api.invalidate_harness_health_cache ~base_path ();
      Graphql_api.invalidate_workspace_memory_cache ~base_path ();
      cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let id_or_fail label = function
  | Ok v -> v
  | Error (err : Authz_id.error) ->
      Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let board_id_or_fail = function
  | Ok id -> id
  | Error error ->
      Alcotest.failf "fixture Board id: %s" (Masc.Board.show_board_error error)

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_raw path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let read_raw path =
  In_channel.with_open_bin path In_channel.input_all

let read_schema_file () =
  let candidates = [ "../schema.graphql"; "schema.graphql" ] in
  match List.find_opt Sys.file_exists candidates with
  | Some path -> read_raw path
  | None -> Alcotest.fail "schema.graphql not found in test working directory"

(* A case that tests who calls names its caller; the rest run as the
   operator. *)
let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?read_cache_stats ?keeper_costs ?runtime_probe ?tool_series ?models_metrics
    ?allow_mutations ?reads_keeper ?board_reader ?reads_attachment ?variables_json
    ?operation_name query =
  let response =
    Graphql_api.handle_query ~config ~caller ?read_cache_stats ?keeper_costs
      ?runtime_probe ?tool_series ?models_metrics ?allow_mutations
      ?reads_keeper ?board_reader ?reads_attachment ?variables_json
      ?operation_name ~query ()
  in
  (match response.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400 Bad Request: %s"
         response.body);
  Yojson.Safe.from_string response.body

let is_uppercase_enum_name s =
  String.length s > 0
  && String.for_all
       (fun c ->
         (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_')
       s

let make_worker_caller ~narrowing () : Auth_gate.authenticated =
  let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string "user-gql-1") in
  let session_id =
    id_or_fail "session_id" (Authz_types.Session_id.of_string "sess-gql-1")
  in
  {
    principal = Authz_types.Principal.Human user_id;
    binding = Auth_gate.Session session_id;
    pat_binding = Authz_types.Pat_binding.Not_pat;
    role = Masc_domain.Worker;
    narrowing;
  }

(* 1. SDL matches checked-in schema.graphql byte-for-byte. *)
let test_sdl_matches_schema_file () =
  let expected = read_schema_file () in
  let actual = Graphql_api.sdl () in
  Alcotest.(check string) "schema.graphql byte-for-byte parity" expected actual

let test_rocq_projection () =
  with_workspace @@ fun ~base_path ~config ->
  let root = Filename.concat base_path "src" in
  Unix.mkdir root 0o700;
  let fixture_path = Filename.concat root in
  Masc_test_deps.with_process_env "MASC_LAUNCH_SOURCE_ROOT" (Some root) @@ fun () ->
  let open Yojson.Safe.Util in
  let loads = ref 0 and clocks = ref 0 in
  let note = function
    | "verification_rocq" -> incr clocks
    | "rocq_report" -> incr loads
    | _ -> ()
  in
  Graphql_api.For_testing.with_memo_load_observer note @@ fun () ->
  ignore (exec_ok ~config "{ verificationRocq { generatedAt } }" : Yojson.Safe.t);
  Alcotest.(check int) "time alone avoids checkout I/O" 0 !loads;
  let read () =
    let data = exec_ok ~config
      {|{ verificationRocq {
            generatedAt status problem inputsSha256 verifiedAt suites { name listed closed }
          }
          other: verificationRocq { generatedAt status } }|}
      |> member "data" in
    let result = data |> member "verificationRocq" in
    List.iter (fun key ->
      Alcotest.(check string) ("aliases share " ^ key)
        (result |> member key |> to_string)
        (data |> member "other" |> member key |> to_string))
      ["generatedAt"; "status"];
    result
  in
  let unavailable = read () in
  Alcotest.(check int) "one clock per request across aliases" 2 !clocks;
  Alcotest.(check int) "aliases share the checkout read" 1 !loads;
  Alcotest.(check string) "missing source" "NO_REGISTRY"
    (unavailable |> member "problem" |> to_string);
  Unix.mkdir (fixture_path "proofs") 0o700;
  Fs_compat.save_file (fixture_path "proofs/suites.tsv")
    "proofs/demo\tMascDemo\tDemo.v\tdemo_laws\tlib/demo\t2\n";
  let pending = read () in
  Alcotest.(check string) "registry without result" "NOT_RUN"
    (pending |> member "status" |> to_string);
  Alcotest.(check bool) "no closed proof claim" true
    (pending |> member "suites" |> index 0 |> member "closed" = `Null);
  Unix.mkdir (fixture_path "artifacts") 0o700;
  Unix.mkdir (fixture_path "artifacts/rocq") 0o700;
  Fs_compat.save_file (fixture_path "artifacts/rocq/verified.json") "{}";
  let stale = read () in
  Alcotest.(check string) "invalid result" "STALE" (stale |> member "status" |> to_string);
  Alcotest.(check string) "typed reason" "INVALID_REPORT" (stale |> member "problem" |> to_string);
  Alcotest.(check bool) "no false timestamp" true (stale |> member "verifiedAt" = `Null);
  Alcotest.(check int) "read again on later requests" 3 !loads
;;

(* 2. Every enum type exposes every expected uppercase variant via __type. *)
let test_enum_exhaustiveness () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let expected_enums =
    [ ( "VerificationRocqStatus", [ "UNAVAILABLE"; "NOT_RUN"; "STALE"; "VERIFIED" ] )
    ; ( "VerificationRocqProblem"
      , [ "NO_REGISTRY"; "INVALID_REGISTRY"; "UNREADABLE_SOURCE"; "INVALID_REPORT"
        ; "INVENTORY_CHANGED"; "INPUTS_CHANGED" ] )
    ; ( "AgentStatus"
      , [ "ACTIVE"; "BUSY"; "LISTENING"; "INACTIVE" ] )
    ; ( "CompletionAuthorityKind"
      , [ "SYSTEM_LLM_AGENT"; "HUMAN_OPERATOR" ] )
    ; ( "DashboardCacheReadyState"
      , [ "FRESH"; "STALE"; "EXPIRED" ] )
    ; ( "DashboardGateAdvisoryJudgment"
      , [ "APPROVE"; "DENY"; "REQUIRE_HUMAN" ] )
    ; ( "DashboardGateApprovalQueuePhase"
      , [ "QUEUED"; "JUDGING"; "HUMAN_REQUIRED"; "BLOCKED" ] )
    ; ( "DashboardGateAuditReadStage"
      , [ "READ_RECENT"; "LIST_RECENT_RESOLVED" ] )
    ; ( "DashboardGateDecisionKind"
      , [ "APPROVE"; "REJECT" ] )
    ; ( "DashboardGateDecisionSource"
      , [ "ALWAYS_ALLOWED"; "AUTO_JUDGE"; "HUMAN_OPERATOR" ] )
    ; ( "DashboardGateExactAttemptQuarantineCause"
      , [ "FLOW_EXECUTION_FAILED"
        ; "CANCELLATION"
        ; "ATTEMPT_REPLAY"
        ; "DOMAIN_INVALID_OUTPUT"
        ; "TERMINAL_PERSISTENCE_FAILURE"
        ] )
    ; ( "DashboardGateExactAttemptStatus"
      , [ "DISPATCH_UNCERTAIN"
        ; "RELEASED_BEFORE_DISPATCH"
        ; "RELEASED_RECOVERY_REQUIRED"
        ; "QUARANTINED"
        ; "RESTART_QUARANTINED"
        ; "COMPLETED"
        ] )
    ; ( "DashboardGateMode"
      , [ "MANUAL"; "AUTO_JUDGE"; "ALWAYS_ALLOW" ] )
    ; ( "DashboardGatePreWorkerUnavailableCode"
      , [ "AUTO_JUDGE_UNAVAILABLE"; "MODE_STATE_INVALID"; "START_RESERVED" ] )
    ; ( "DashboardShellDiskHealthStatus"
      , [ "HEALTHY"; "LOW_SPACE"; "CRITICAL_SPACE"; "EXHAUSTED_ENOSPC"
        ; "PROBE_UNAVAILABLE" ] )
    ; ( "DashboardShellDiskStatus"
      , [ "OK"; "WARNING"; "CRITICAL"; "ERROR"; "UNAVAILABLE" ] )
    ; ( "DashboardShellDiskStatusReason"
      , [ "LOW_DISK_SPACE"; "CRITICAL_DISK_SPACE"; "DISK_PROBE_UNAVAILABLE"
        ; "STORAGE_SPACE_EXHAUSTED_ENOSPC" ] )
    ; ( "GoalActivitySource"
      , [ "TASK"; "APPROVAL"; "RUNTIME"; "GOAL_METADATA"; "MULTIPLE" ] )
    ; ( "GoalEvaluatedVerdictDecision"
      , [ "APPROVED"; "REJECTED" ] )
    ; ( "GoalMeasureDirection"
      , [ "AT_LEAST"; "AT_MOST" ] )
    ; ( "GoalMeasurementUnavailableReason"
      , [ "SOURCE_UNAVAILABLE"; "EVIDENCE_UNRESOLVABLE" ] )
    ; ( "GoalMirrorStatusKind"
      , [ "MIRROR_ABSENT"
        ; "MIRROR_UNREADABLE"
        ; "MIRROR_NONREGULAR"
        ; "MIRROR_DECODES"
        ; "MIRROR_REJECTED"
        ] )
    ; ( "GoalPhaseKind"
      , [ "EXECUTING"
        ; "VERIFYING"
        ; "AWAITING_CONFIRMATION"
        ; "COMPLETED"
        ; "DROPPED"
        ; "PAUSED"
        ; "BLOCKED"
        ] )
    ; ( "GoalResetStepKind"
      , [ "REPAIR_FIELD"
        ; "RESET_GOAL_STORE"
        ; "RESTORE_PERMISSION"
        ; "INSPECT_PATH"
        ] )
    ; ( "GoalResumablePhase"
      , [ "EXECUTING"; "VERIFYING"; "AWAITING_CONFIRMATION" ] )
    ; ( "GoalUnavailableReasonKind"
      , [ "MISSING_AFTER_INIT"
        ; "UNREADABLE"
        ; "NONREGULAR"
        ; "NOT_JSON"
        ; "SCHEMA_REJECTED"
        ] )
    ; ( "GoalVerificationReviewKind"
      , [ "PROOF" ] )
    ; ( "HarnessEvaluationGate"
      , [ "STRUCTURED_TOOL"; "INVALID_VERDICT"; "EVALUATOR_UNAVAILABLE" ] )
    ; ( "HarnessRailStatus"
      , [ "HEALTHY"; "WARNING"; "STALE"; "IDLE" ] )
    ; ( "HarnessVerdictDecision"
      , [ "APPROVE"; "REJECT" ] )
    ; ( "KeeperAskMode"
      , [ "SINGLE"; "MULTI" ] )
    ; ( "KeeperAskReturnsTo"
      , [ "KEEPER"; "SLACK_DIRECT_MESSAGE"; "SLACK_CONVERSATION"; "DISCORD_CONVERSATION"
        ; "ELSEWHERE" ] )
    ; ( "KeeperAskScope"
      , [ "KEEPER"; "FLEET" ] )
    ; ( "McpClientSource"
      , [ "AGENT_RECORD"; "WORKSPACE_STATE"; "KEEPER_REGISTRY" ] )
    ; ( "PatchbayLaneArchetype"
      , [ "GOAL"; "PIPELINE"; "WATCH"; "SOLO" ] )
    ; ( "PatchbayMemberStatus"
      , [ "IDLE"; "BUSY"; "STOPPED" ] )
    ; ( "PatchbayToolCategory"
      , [ "PLAN"
        ; "OPERATOR"
        ; "RUN"
        ; "AGENT"
        ; "TASK"
        ; "STATE"
        ; "CONTROL"
        ; "TIMELINE"
        ; "SCHEDULE"
        ; "CODE"
        ; "MISC"
        ; "WIKI"
        ; "EXTERNAL"
        ; "INLINE"
        ; "KEEPER_TASK"
        ; "GOAL"
        ; "BOARD"
        ; "KEEPER"
        ; "MCP"
        ; "TOOL"
        ] )
    ; ( "PatchbayUnresolvedStatus"
      , [ "MISSING_GROUP"; "INVALID_REFERENCE"; "UNREADABLE_GROUP" ] )
    ; ( "PatchbayUtilityKind"
      , [ "GATE"; "SWITCH"; "FUSION_INPUT"; "FUSION_PANEL"; "FUSION_JUDGE"; "FUSION_FINAL"; "FUSION_OUTPUT" ] )
    ; ( "PatchbayWakeMode"
      , [ "STEER"; "NOW"; "AT_TICK"; "CARRY" ] )
    ; ( "PublishedArtifactFormat"
      , [ "MARKDOWN"; "HTML" ] )
    ; ( "RuntimeAssignmentSource"
      , [ "EXPLICIT"; "DEFAULT" ] )
    ; ( "RuntimeAttemptFailure"
      , [ "SERVER_ERROR"
        ; "PROVIDER_CAPACITY"
        ; "NETWORK_TRANSIENT"
        ; "PROVIDER_TIMEOUT"
        ] )
    ; ( "RuntimeQuotaRestCause"
      , [ "PAYMENT_REFUSED"; "PROVIDER_QUOTA_REFUSED"; "USAGE_READ" ] )
    ; ( "RuntimeStorePartialReason"
      , [ "DEPTH_LIMIT"; "ENTRY_LIMIT"; "SCAN_READ_FAILED" ] )
    ; ( "RuntimeStoreUnavailableReason"
      , [ "NOT_A_DIRECTORY"; "ROOT_READ_FAILED" ] )
    ; ( "ScheduleActorKind"
      , [ "HUMAN_OPERATOR"; "AUTOMATED_ACTOR"; "SYSTEM" ] )
    ; ( "ScheduleDispatchReceiptKind"
      , [ "KEEPER_WAKE_ENQUEUED"
        ; "LANE_ACT_HANDED_OVER"
        ; "KEEPER_RECEIPT_DELIVERED"
        ; "PATCHBAY_TICK_EMITTED"
        ; "UNRECOGNIZED"
        ] )
    ; ( "ScheduleFsmState"
      , [ "RUNNING"; "DUE"; "SCHEDULED"; "IDLE" ] )
    ; ( "ScheduleKeeperWakeDelivery"
      , [ "QUEUE"; "RECEIPT"; "PATCHBAY" ] )
    ; ( "ScheduleKeeperWakeUrgency"
      , [ "IMMEDIATE"; "NORMAL"; "LOW" ] )
    ; ( "SchedulePayloadSupport"
      , [ "SUPPORTED"; "UNSUPPORTED"; "UNKNOWN" ] )
    ; ( "ScheduleQueueStatus"
      , [ "MATCHED_PENDING"
        ; "RETAINED_TERMINAL_WAKE"
        ; "WITHDRAWN_AT_CANCEL"
        ; "NOT_FOUND"
        ; "MATCHED_TERMINAL_COMPLETED"
        ; "MATCHED_TERMINAL_CANCELLED"
        ; "TERMINAL_PROJECTION_PENDING"
        ; "TRANSFER_PROJECTION_PENDING"
        ; "EVIDENCE_INVALID"
        ; "READ_ERROR"
        ; "UNRECOGNIZED_RECEIPT"
        ] )
    ; ( "ScheduleReactionStatus"
      , [ "CONFLICTING_TERMINAL_EVIDENCE"
        ; "MATCHED_TERMINAL_CANCELLED"
        ; "MATCHED_CONSUMED_ACK"
        ; "MATCHED_TURN_FINISHED"
        ; "MATCHED_TURN_STARTED"
        ; "MATCHED_STIMULUS"
        ; "NOT_FOUND"
        ; "QUARANTINED"
        ; "READ_ERROR"
        ; "MISSING_STIMULUS_ID"
        ; "INVALID_STIMULUS_ID"
        ; "UNRECOGNIZED_RECEIPT"
        ] )
    ; ( "ScheduleRunnerStatus"
      , [ "NOT_STARTED"; "RUNNING"; "STALE"; "DEGRADED"; "OK" ] )
    ; ( "ScheduleSource"
      , [ "OPERATOR_REQUEST"; "AUTOMATED_REQUEST"; "SYSTEM_REQUEST" ] )
    ; ( "ScheduleStatus"
      , [ "SCHEDULED"
        ; "DUE"
        ; "RUNNING"
        ; "SUCCEEDED"
        ; "FAILED"
        ; "CANCELLED"
        ; "EXPIRED"
        ] )
    ; ( "ScheduleTurnDisposition"
      , [ "COMPLETED"
        ; "CHECKPOINTED"
        ; "INPUT_REQUIRED"
        ; "CANCELLED"
        ; "SKIPPED"
        ; "FAILED"
        ; "RESTED"
        ] )
    ; ( "ScheduleWakeSettlementKind"
      , [ "ACCEPTED"
        ; "SCHEDULE_REJECTED"
        ; "OCCURRENCE_REJECTED"
        ; "RETRYABLE_FAILURE"
        ; "PROCESS_INTERRUPTED"
        ; "UNSUPPORTED_PAYLOAD"
        ; "CANCELLED_SCHEDULE"
        ; "ORPHANED_ATTEMPT"
        ] )
    ; ( "ScheduleWakeStatus"
      , [ "RUNNING"; "SUCCEEDED"; "FAILED" ] )
    ; ( "TaskLoopWindow"
      , [ "DAY"; "WEEK"; "MONTH" ] )
    ; ( "TaskRejectionDelivery"
      , [ "AWAITING_DELIVERY"; "DELIVERED" ] )
    ; ( "VerificationInfrastructureStage"
      , [ "REVIEW_PREPARATION"; "LOOKUP_SURFACE" ] )
    ; ( "VerificationToolDisposition"
      , [ "COMPLETED"; "DEFERRED"; "FAILED" ] )
    ; ( "WorldMemoryChangeKind"
      , [ "FACT_UPSERTED"; "FACT_LIFECYCLE_CHANGED"; "EDGE_ADDED"
        ; "INDEX_UPSERTED"; "DIGEST_COMMITTED" ] )
    ; ( "KeeperOwnershipKind"
      , [ "OPERATOR"; "PERSON"; "UNKNOWN" ] )
    ; ( "KeeperAttentionState"
      , [ "CLEAR"; "RETRYING"; "BLOCKED" ] )
    ; ( "KeeperPathRestStatus"
      , [ "SERVING"; "RESTING" ] )
    ; ( "KeeperContextProvenance"
      , [ "MEASURED"; "ESTIMATED"; "UNAVAILABLE" ] )
    ; ( "KeeperPreparationRequirement"
      , [ "RUNTIME_CHECK_REQUIRED"
        ; "SANDBOX_CHECK_REQUIRED"
        ; "DECLARATION_INVALID"
        ] )
    ; ( "KeeperTurnLane"
      , [ "AUTONOMOUS"; "CHAT_OPERATION"; "MAINTENANCE" ] )
    ; ( "KeeperTurnActivity"
      , [ "PREPARING"
        ; "AWAITING_RESPONSE"
        ; "RECEIVING_RESPONSE"
        ; "TOOL_OBSERVED"
        ; "FAILED"
        ] )
    ; ( "KeeperTurnResponseChannel"
      , [ "NO_CONTENT"; "PREFILL"; "THINKING"; "TEXT" ] )
    ; ( "KeeperTurnToolStage"
      , [ "REQUESTED"; "EXECUTING" ] )
    ; ( "KeeperTurnPreparationPhase"
      , [ "TASK"
        ; "WORLD"
        ; "CONTEXT"
        ; "PROMPT"
        ; "TOOLS"
        ; "SKILLS"
        ; "LANE_INPUTS"
        ; "WORKSPACE_MEMORY"
        ; "WIKI"
        ] )
    ; ( "KeeperTurnPreparationState"
      , [ "ACTIVE"; "PREPARED"; "REJECTED"; "RAISED"; "CANCELLED" ] )
    ; ( "KeeperTurnWaitingState"
      , [ "IDLE"; "BUSY"; "WAITING"; "DEFERRED" ] )
    ]
  in
  let open Yojson.Safe.Util in
  List.iter
    (fun (enum_name, expected_values) ->
      let query =
        Printf.sprintf
          {|{ __type(name: %S) { kind enumValues { name } } }|}
          enum_name
      in
      let json = exec_ok ~config query in
      let typ = json |> member "data" |> member "__type" in
      Alcotest.(check string)
        (enum_name ^ " kind") "ENUM"
        (typ |> member "kind" |> to_string);
      let actual_values =
        typ |> member "enumValues" |> to_list
        |> List.map (fun ev -> ev |> member "name" |> to_string)
      in
      List.iter
        (fun v ->
          Alcotest.(check bool)
            (enum_name ^ "." ^ v ^ " uppercase")
            true (is_uppercase_enum_name v))
        actual_values;
      Alcotest.(check (list string))
        (enum_name ^ " values") expected_values actual_values)
    expected_enums

(* 3. planning returns PlanningSnapshot (3 measure shapes, Paused resumePhase,
      rollup, taskBacklog, criterionReview, verification) + node(id:) round-trip
      + cache invalidation. *)
let test_planning_snapshot_and_node_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let count_measure =
    Goal_measure.count
      ~noun:(ok_or_fail "noun" (Goal_measure.make_label "routes"))
      ~total:(ok_or_fail "total" (Goal_measure.make_count 4))
  in
  let quantity_measure =
    Goal_measure.quantity
      ~unit:(ok_or_fail "unit" (Goal_measure.make_label "ms"))
      ~direction:Goal_measure.At_most
      ~target:(ok_or_fail "target" (Goal_measure.make_finite 250.0))
  in
  let done_when_measure =
    Goal_measure.done_when
      ~condition:
        (ok_or_fail "condition"
           (Goal_measure.make_label "All Stage 1 checks pass"))
  in
  let g1, _, _ =
    match
      Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-count"
        ~title:"Count goal" ~measure:count_measure ~procedure:"Run count check"
        ~priority:1 ()
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  let g2, _, _ =
    match
      Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-qty"
        ~title:"Quantity goal" ~measure:quantity_measure
        ~procedure:"Measure p95 latency" ~priority:2 ()
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  let g3, _, _ =
    match
      Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-done"
        ~title:"Done-when goal" ~measure:done_when_measure
        ~procedure:"Verify CI" ~priority:3 ()
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  (* Pause g2 with explicit resume target Verifying so resumePhase is verified. *)
  let paused_g2 =
    { g2 with phase = Goal_phase.Paused Goal_phase.Resume_verifying }
  in
  Goal_store.write_state config
    {
      version = 4;
      updated_at = g3.updated_at;
      goals = [ g1; paused_g2; g3 ];
      pending_events = []; measurement_revision_bound = None;
    };
  ignore
    (Workspace.add_task config ~title:"GraphQL backlog task" ~priority:2
       ~description:"stage 1 check");
  Graphql_api.invalidate_planning_cache ~base_path ();
  let query =
    {|{
        planning {
          __typename
          ... on PlanningSnapshot {
            generatedAt
            rollup {
              activeCount
              verifyingCount
              awaitingConfirmationCount
              doneCount
              droppedCount
              pausedCount
              blockedCount
            }
            taskBacklog {
              todo
              claimed
              inProgress
              awaitingVerification
              done
              cancelled
            }
            goals {
              id
              goalId
              title
              priority
              phase { kind resumePhase }
              measure {
                __typename
                ... on GoalCountMeasure { noun total }
                ... on GoalQuantityMeasure { unit direction target }
                ... on GoalDoneWhenMeasure { condition }
              }
              criterionReview { __typename }
              verification {
                __typename
                ... on GoalVerificationRecord {
                  submittedEvidenceCount
                  completion { __typename }
                }
              }
            }
          }
        }
      }|}
  in
  let json = exec_ok ~config query in
  let open Yojson.Safe.Util in
  let planning = json |> member "data" |> member "planning" in
  Alcotest.(check string)
    "planning typename" "PlanningSnapshot"
    (planning |> member "__typename" |> to_string);
  let generated_1 = planning |> member "generatedAt" |> to_string in
  Alcotest.(check bool) "non-empty generatedAt" true (String.length generated_1 > 0);
  (* Repeat read without invalidation hits the domain snapshot cache (identical generatedAt). *)
  let json_cached = exec_ok ~config "{ planning { ... on PlanningSnapshot { generatedAt } } }" in
  Alcotest.(check string)
    "cached generatedAt stable for ETag 304" generated_1
    (json_cached |> member "data" |> member "planning" |> member "generatedAt"
     |> to_string);
  let rollup = planning |> member "rollup" in
  Alcotest.(check int) "activeCount" 2 (rollup |> member "activeCount" |> to_int);
  Alcotest.(check int) "pausedCount" 1 (rollup |> member "pausedCount" |> to_int);
  let backlog = planning |> member "taskBacklog" in
  Alcotest.(check int) "task todo" 1 (backlog |> member "todo" |> to_int);
  let goals = planning |> member "goals" |> to_list in
  Alcotest.(check int) "goal count" 3 (List.length goals);
  let find_goal gid =
    List.find (fun g -> g |> member "goalId" |> to_string = gid) goals
  in
  let j1 = find_goal "goal-count" in
  Alcotest.(check string)
    "g1 measure typename" "GoalCountMeasure"
    (j1 |> member "measure" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "g1 noun" "routes"
    (j1 |> member "measure" |> member "noun" |> to_string);
  Alcotest.(check int)
    "g1 total" 4
    (j1 |> member "measure" |> member "total" |> to_int);
  Alcotest.(check string)
    "g1 criterionReview typename" "GoalCriterionReviewUnchecked"
    (j1 |> member "criterionReview" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "g1 verification typename" "GoalVerificationRecord"
    (j1 |> member "verification" |> member "__typename" |> to_string);
  let j2 = find_goal "goal-qty" in
  Alcotest.(check string)
    "g2 phase kind" "PAUSED"
    (j2 |> member "phase" |> member "kind" |> to_string);
  Alcotest.(check string)
    "g2 resumePhase" "VERIFYING"
    (j2 |> member "phase" |> member "resumePhase" |> to_string);
  Alcotest.(check string)
    "g2 measure typename" "GoalQuantityMeasure"
    (j2 |> member "measure" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "g2 direction" "AT_MOST"
    (j2 |> member "measure" |> member "direction" |> to_string);
  let j3 = find_goal "goal-done" in
  Alcotest.(check string)
    "g3 measure typename" "GoalDoneWhenMeasure"
    (j3 |> member "measure" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "g3 condition" "All Stage 1 checks pass"
    (j3 |> member "measure" |> member "condition" |> to_string);
  (* Relay node(id:) round-trip *)
  let global_id = j1 |> member "id" |> to_string in
  Alcotest.(check string)
    "Goal global id parity"
    Graphql_node_ref.(encode (Goal "goal-count"))
    global_id;
  let node_json =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String global_id) ])
      {|query NodeRoundtrip($id: ID!) {
          node(id: $id) {
            __typename
            id
            ... on Goal { goalId title }
          }
        }|}
  in
  let node = node_json |> member "data" |> member "node" in
  Alcotest.(check string) "node typename" "Goal" (node |> member "__typename" |> to_string);
  Alcotest.(check string) "node id" global_id (node |> member "id" |> to_string);
  Alcotest.(check string) "node goalId" "goal-count" (node |> member "goalId" |> to_string);
  Alcotest.(check string) "node title" "Count goal" (node |> member "title" |> to_string)

(* 4. Corrupt goals.json surfaces GoalStoreUnavailable union cleanly. *)
let test_goal_store_unavailable_union () =
  with_workspace @@ fun ~base_path ~config ->
  let goals_file = Goal_store.goals_path config in
  write_raw goals_file "{not valid json";
  Graphql_api.invalidate_planning_cache ~base_path ();
  let json =
    exec_ok ~config
      {|{
          planning {
            __typename
            ... on GoalStoreUnavailable {
              reason
              field
              file
              mirror { status goalCount }
              resetStep
            }
          }
        }|}
  in
  let open Yojson.Safe.Util in
  let planning = json |> member "data" |> member "planning" in
  Alcotest.(check string)
    "unavailable typename" "GoalStoreUnavailable"
    (planning |> member "__typename" |> to_string);
  Alcotest.(check string)
    "unavailable reason" "NOT_JSON"
    (planning |> member "reason" |> to_string);
  Alcotest.(check bool)
    "unavailable field is null for NOT_JSON" true
    (planning |> member "field" = `Null);
  Alcotest.(check string)
    "unavailable file" goals_file
    (planning |> member "file" |> to_string);
  Alcotest.(check string)
    "unavailable mirror status" "MIRROR_ABSENT"
    (planning |> member "mirror" |> member "status" |> to_string);
  Alcotest.(check string)
    "unavailable resetStep" "RESET_GOAL_STORE"
    (planning |> member "resetStep" |> to_string)

(* 5. Member narrowed by a Permission_set lacking CanReadState is denied. *)
let test_permission_set_narrowing_denies_reads () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-no-read-state")
  in
  let narrowed_caller =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "tasks-write-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ];
           })
      ()
  in
  let unnarrowed_caller = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let open Yojson.Safe.Util in
  let ok_json =
    exec_ok ~config ~caller:unnarrowed_caller
      "{ planning { __typename } }"
  in
  Alcotest.(check string)
    "unnarrowed worker allowed" "PlanningSnapshot"
    (ok_json |> member "data" |> member "planning" |> member "__typename"
     |> to_string);
  let denied_planning =
    exec_ok ~config ~caller:narrowed_caller
      "{ planning { __typename } }"
  in
  let planning_errors = denied_planning |> member "errors" |> to_list in
  Alcotest.(check bool)
    "narrowed worker gets planning error" true
    (List.length planning_errors >= 1);
  let denied_goals =
    exec_ok ~config ~caller:narrowed_caller
      "{ goals { __typename } }"
  in
  let goals_errors = denied_goals |> member "errors" |> to_list in
  Alcotest.(check bool)
    "narrowed worker gets goals error" true
    (List.length goals_errors >= 1);
  let denied_keeper_groups =
    exec_ok ~config ~caller:narrowed_caller
      "{ keeperGroups { __typename } }"
  in
  let keeper_groups_errors =
    denied_keeper_groups |> member "errors" |> to_list
  in
  Alcotest.(check bool)
    "narrowed worker gets keeperGroups error" true
    (List.length keeper_groups_errors >= 1);
  List.iter
    (fun (label, query) ->
      let resp = exec_ok ~config ~caller:narrowed_caller query in
      let errs = resp |> member "errors" |> to_list in
      Alcotest.(check bool)
        ("narrowed worker gets " ^ label ^ " error")
        true
        (List.length errs >= 1))
    [ ("verificationRuns", "{ verificationRuns { __typename } }")
    ; ("verificationRocq", "{ verificationRocq { generatedAt } }")
    ; ( "verificationRequests"
      , "{ verificationRequests(view: ALL) { truncated } }" )
    ; ("goalVerificationRuns", "{ goalVerificationRuns { generatedAt } }")
    ; ("runtimeObservables", "{ runtimeObservables { lastWriteUnixtime } }")
    ; ("dashboardShell", "{ dashboardShell { generatedAt } }")
    ; ("tuiPreferences", "{ tuiPreferences { theme } }")
    ; ("wikiIndex", "{ wikiIndex { pagesTotal } }")
    ; ("wikiLog", "{ wikiLog { totalLines } }")
    ; ("wikiLint", "{ wikiLint { pagesTotal } }")
    ; ("wikiPage", "{ wikiPage(slug: \"ops\") { slug } }")
    ; ("wikiPages", "{ wikiPages(slugs: []) { id } }")
    ; ("wikiSearch", "{ wikiSearch(query: \"ops\") { query } }")
    ; ("worldMemory", "{ worldMemory { state } }")
    ; ("dashboardGate", "{ dashboardGate { generatedAt } }")
    ; ("sandboxes", "{ sandboxes { __typename } }")
    ; ("keeperCleanup", "{ keeperCleanup { results { keeper } } }")
    ; ("keeperSandbox", "{ keeperSandbox(keeper: \"alpha\") { __typename } }")
    ; ("workspaceMemoryLedger", "{ workspaceMemoryLedger { status } }")
    ; ("workspaceMemoryContext", "{ workspaceMemoryContext { generatedAt } }")
    ; ("runtimeResolved", "{ runtimeResolved { generatedAt } }")
    ; ("presets", "{ presets { presets { name } } }")
    ; ("preset", "{ preset(name: \"default\") { __typename } }")
    ; ("skills", "{ skills { __typename } }")
    ; ("runtimeMetrics", "{ runtimeMetrics { __typename } }")
    ; ("gateConnectors", "{ gateConnectors { connectorId } }")
    ; ( "gateConnectorNames"
      , "{ gateConnectorNames(connector: \"discord\", scope: CHANNEL) { connectorId } }" )
    ; ("gateSlackAppChannels", "{ gateSlackAppChannels(keeper: \"alpha\") { id } }")
    ; ( "keeperBoardAttention"
      , "{ keeperBoardAttention(keeper: \"alpha\") { keepers { keeperName } } }" )
    ; ( "keeperWaitingInventory"
      , "{ keeperWaitingInventory(keeper: \"alpha\") { keeperCount } }" )
    ; ( "keeperToolStats"
      , "{ keeperToolStats(keeper: \"alpha\") { totalEntries } }" )
    ; ( "keeperToolCalls"
      , "{ keeperToolCalls(keeper: \"alpha\") { count } }" )
    ; ( "keeperToolCallsByExecutionIds"
      , "{ keeperToolCallsByExecutionIds(keeper: \"alpha\", executionIds: [\"e1\"]) { tool } }" )
    ; ( "keeperTurnRecords"
      , "{ keeperTurnRecords(keeper: \"alpha\") { skippedRows } }" )
    ; ( "keeperFailedTurns"
      , "{ keeperFailedTurns(keepers: [\"alpha\"]) { hiddenKeepers } }" )
    ; ( "connectorTurns"
      , "{ connectorTurns(first: 1, keepers: [\"alpha\"]) { hiddenKeepers } }" )
    ; ( "keeperCheckpoints"
      , "{ keeperCheckpoints(keeper: \"alpha\") { keeper } }" )
    ; ( "keeperPromptCaptures"
      , "{ keeperPromptCaptures(keeper: \"alpha\") { keeper } }" )
    ; ("prompts", "{ prompts { heldBack { key } } }")
    ; ("repositoryPulls", "{ repositoryPulls { repositoriesError } }")
    ; ("publishedArtifactChecks", "{ publishedArtifactChecks { __typename } }")
    ; ("runtimeParams", "{ runtimeParams { key } }")
    ; ("laneRuns", "{ laneRuns { runId } }")
    ; ("laneRunsPage", "{ laneRunsPage { count } }")
    ; ("laneRun", "{ laneRun(runId: \"run-1\") { __typename } }")
    ; ( "keeperMetrics"
      , "{ keeperMetrics(keeper: \"alpha\") { keeper } }" )
    ; ("taskLoop", "{ taskLoop(window: WEEK) { __typename } }")
    ; ("setupInventory", "{ setupInventory { integrations { id } } }")
    ; ("harnessHealth", "{ harnessHealth { generatedAt } }")
    ; ("runtimeConfigRaw", "{ runtimeConfigRaw { path } }")
    ; ("runtimeAccounts", "{ runtimeAccounts { label } }")
    ; ("modelSettings", "{ modelSettings { generatedAt } }")
    ; ("modelConnections", "{ modelConnections { found { label } } }")
    ; ( "verificationEvidence"
      , "{ verificationEvidence(taskId: \"t\", verificationId: \"v\") { taskId } }" )
    ; ("toolQuality", "{ toolQuality(windowHours: 24.0) { total } }")
    ; ("keeperEfficiency", "{ keeperEfficiency { month } }")
    ; ("keeperGatewaySpend", "{ keeperGatewaySpend(days: 1) { daysWithRows } }")
    ; ("keeperAsks", "{ keeperAsks { __typename } }")
    ; ("scheduledAutomation", "{ scheduledAutomation { __typename } }")
    ; ("candleLedger", "{ candleLedger { __typename } }")
    ; ( "goalCandle"
      , "{ goalCandle(goalId: \"g1\", expectedBasePath: \"/tmp\", expectedMascRoot: \"/tmp/.masc\") { __typename } }" )
    ; ("dashboardTools", "{ dashboardTools { __typename } }")
    ; ("providerUsageHistory", "{ providerUsageHistory { __typename } }")
    ; ("dashboardLogs", "{ dashboardLogs { returned } }")
    ; ("keeperSandboxLogs", "{ keeperSandboxLogs(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryFacts", "{ keeperMemoryFacts(keeper: \"alpha\") { keeper } }")
    ; ("keeperMemoryJournal", "{ keeperMemoryJournal(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryOsInternals", "{ keeperMemoryOsInternals(keeper: \"alpha\") { keeper } }")
    ; ("keeperPersonalMemory", "{ keeperPersonalMemory(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryHealth", "{ keeperMemoryHealth { schema } }")
    ; ("memoryDiff", "{ memoryDiff(scope: WORLD) { __typename } }")
    ; ("goalConfirmation", "{ goalConfirmation(goalId: \"g1\") { __typename } }")
    ; ("configSchema", "{ configSchema(target: \"runtime\") { __typename } }")
    ; ("taskInspection", "{ taskInspection(taskId: \"t1\") { __typename } }")
    ; ("laneAddons", "{ laneAddons { __typename } }")
    ; ("laneAddonAsks", "{ laneAddonAsks { __typename } }")
    ; ("laneAddonPackageCatalog", "{ laneAddonPackageCatalog { __typename } }")
    ; ( "laneAddonPackagePreview"
      , "{ laneAddonPackagePreview(manifestPath: \"lane.toml\") { __typename } }" )
    ; ( "laneAddonDeclaration"
      , "{ laneAddonDeclaration(sourcePath: \"demo.toml\") { __typename } }" )
    ; ("laneAddonSlice", "{ laneAddonSlice { __typename } }")
    ; ( "laneAddonActionStatus"
      , "{ laneAddonActionStatus(instanceId: \"i1\", requestId: \"r1\") { __typename } }" )
    ];
  let gid = Graphql_node_ref.(encode (Goal "missing-goal")) in
  let denied_node =
    exec_ok ~config ~caller:narrowed_caller
      ~variables_json:(`Assoc [ ("id", `String gid) ])
      "query Q($id: ID!) { node(id: $id) { id } }"
  in
  let node_errors = denied_node |> member "errors" |> to_list in
  Alcotest.(check bool)
    "narrowed worker gets node(id:) error" true
    (List.length node_errors >= 1);
  let denied_clients =
    exec_ok ~config ~caller:narrowed_caller
      "{ mcpClients { generatedAt readFailures } }"
  in
  Alcotest.(check bool)
    "narrowed worker gets mcpClients error" true
    (List.length (denied_clients |> member "errors" |> to_list) >= 1);
  let denied_cache =
    exec_ok ~config ~caller:narrowed_caller
      ~read_cache_stats:Dashboard_cache.stats_snapshot
      "{ cacheStats { entries } }"
  in
  Alcotest.(check bool)
    "narrowed worker gets cacheStats error" true
    (List.length (denied_cache |> member "errors" |> to_list) >= 1);
  List.iter
    (fun field_name ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name)
        true
        (List.exists
           (fun (parent, field, perm) ->
             parent = "Query"
             && field = field_name
             && perm = Graphql_api.Holds Masc_domain.CanReadState)
           Graphql_api.field_permissions))
    [ "planning"
    ; "goals"
    ; "keeperGroups"
    ; "verificationRuns"
    ; "verificationRocq"
    ; "verificationRequests"
    ; "goalVerificationRuns"
    ; "runtimeObservables"
    ; "dashboardShell"
    ; "mcpClients"
    ; "repositories"
    ; "workspaceMemoryLedger"
    ; "keeperToolApprovals"
    ; "prompts"
    ; "keeperToolApprovalModes"
    ; "boardHearths"
    ; "boardSubBoards"
    ; "boardPost"
    ; "boardPosts"
    ; "cacheStats"
    ; "runtimeResolved"
    ; "presets"
    ; "preset"
    ; "skills"
    ; "runtimeParams"
    ; "taskLoop"
    ; "workspaceMemoryContext"
    ; "harnessHealth"
    ; "tasks"
    ; "repositoryPulls"
    ; "wikiIndex"
    ; "wikiLog"
    ; "wikiLint"
    ; "wikiPage"
    ; "wikiPages"
    ; "wikiSearch"
    ; "worldMemory"
    ; "keeperAsks"
    ; "scheduledAutomation"
    ; "publishedArtifacts"
    ; "publishedArtifact"
    ; "keeperTurns"
    ; "keeperSandbox"
    ; "candleLedger"
    ; "dashboardTools"
    ; "keeperSandboxLogs"
    ; "keeperMemoryFacts"
    ; "keeperMemoryJournal"
    ; "keeperMemoryOsInternals"
    ; "keeperPersonalMemory"
    ; "keeperMemoryHealth"
    ; "memoryDiff"
    ; "taskInspection"
    ; "laneAddons"
    ; "laneAddonAsks"
    ; "laneAddonPackageCatalog"
    ; "laneAddonPackagePreview"
    ; "laneAddonSlice"
    ; "laneAddonActionStatus"
    ; "tuiPreferences"
    ];
  List.iter
    (fun field_name ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name ^ " with CanAdmin")
        true
        (List.exists
           (fun (parent, field, perm) ->
             parent = "Query"
             && field = field_name
             && perm = Graphql_api.Holds Masc_domain.CanAdmin)
           Graphql_api.field_permissions))
    [ "dashboardLogs"
    ; "gateConnectorNames"
    ; "gateSlackAppChannels"
    ; "keeperCleanup"
    ; "publishedArtifactChecks"
    ];
  Alcotest.(check bool)
    "field_permissions declares Query.sandboxes with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "sandboxes"
         && perm = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.laneAddonDeclaration with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "laneAddonDeclaration"
         && perm = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.goalCandle with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "goalCandle"
         && perm = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.providerUsageHistory with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "providerUsageHistory"
         && perm = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.goalConfirmation with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "goalConfirmation"
         && perm = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.configSchema with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "configSchema"
         && perm = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.keepers with CanBroadcast"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "keepers"
         && perm = Graphql_api.Holds Masc_domain.CanBroadcast)
       Graphql_api.field_permissions)

(* 6. Pre-execution validation catches unknown fields in empty lists, unvisited
      union branches, excessive query depth, and mutations when disallowed. *)
let test_pre_execution_validation_and_mutation_gate () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let assert_bad_request label ?(allow_mutations = true) query =
    let resp =
      Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ()) ~allow_mutations
        ~query ()
    in
    match resp.status with
    | `Bad_request -> ()
    | `OK ->
        Alcotest.failf "%s: expected Bad_request, got OK: %s" label resp.body
  in
  assert_bad_request "unknown field inside empty goals list"
    "{ planning { ... on PlanningSnapshot { goals { bogusField } } } }";
  assert_bad_request "unknown field inside empty keeperGroups list"
    "{ keeperGroups { __typename ... on KeeperGroupsSnapshot { groups { bogusField } } } }";
  assert_bad_request "unknown field inside unvisited union branch"
    "{ planning { ... on GoalStoreUnavailable { bogusField } } }";
  assert_bad_request "mutation disallowed on GET" ~allow_mutations:false
    "mutation M { __typename }";
  (* Fragment nesting is transparent to depth: only field nesting counts
     toward max_query_depth, so a fragment-wrapped shallow query validates
     however deep the fragments nest. The selection-visit budget still
     bounds total expansion below. *)
  let deep_query =
    let rec wrap n inner =
      if n <= 0 then inner else wrap (n - 1) ("... on Query { " ^ inner ^ " }")
    in
    "{ " ^ wrap (Graphql_api.max_query_depth + 2) "__typename" ^ " }"
  in
  (match Graphql_parser.parse deep_query with
   | Error err -> Alcotest.failf "deep_query failed to parse: %s" err
   | Ok doc ->
       (match Graphql_api.validate_document doc with
        | Ok () -> ()
        | Error err ->
            Alcotest.failf "fragment-nested query should validate: %s" err));
  (* POST JSON body with non-object variables is rejected with Bad_request. *)
  let bad_vars =
    Graphql_api.handle_request ~config ~caller:(Masc_test_deps.operator_caller ())
      ~find_document:(fun id -> Alcotest.failf "this request names no document id: %s" id)
      {|{"query":"{ __typename }","variables":[1,2,3]}|}
  in
  Alcotest.(check bool)
    "non-object variables rejected" true
    (bad_vars.status = `Bad_request);
  (* Overflowing integer literal returns Bad_request instead of uncaught Failure. *)
  assert_bad_request "overflowing integer literal"
    "{ node(id: 99999999999999999999999999999) { id } }";
  (* Unused cyclic fragment definitions are rejected before execution. *)
  assert_bad_request "unused cyclic fragments"
    "{ __typename } fragment A on Query { ...B } fragment B on Query { ...A }";
  (* Exponential DAG fragment bomb is rejected by the selection-visit budget. *)
  let dag_query =
    let defs =
      List.init 11 (fun i ->
        let n = i + 1 in
        Printf.sprintf "fragment F%d on Query { ...F%d ...F%d }" n i i)
    in
    "{ ...F11 } fragment F0 on Query { __typename } " ^ String.concat " " defs
  in
  assert_bad_request "DAG fragment bomb" dag_query;
  (* Recursive introspection query exceeding max_query_depth is rejected. *)
  let deep_introspection =
    let rec wrap n inner =
      if n <= 0 then inner else wrap (n - 1) ("ofType { " ^ inner ^ " }")
    in
    "{ __schema { types { " ^ wrap (Graphql_api.max_query_depth + 1) "name"
    ^ " } } }"
  in
  assert_bad_request "deep recursive introspection" deep_introspection

(* 7. Relay-shaped query: named fragment spread, inline fragments, __typename,
      variables, @include / @skip directives. *)
let test_relay_shaped_query () =
  with_workspace @@ fun ~base_path ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Relay works"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-relay"
         ~title:"Relay goal" ~measure ~procedure:"Run relay-compiler"
         ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  Graphql_api.invalidate_planning_cache ~base_path ();
  let query =
    {|query RelayPlanningQuery($withReview: Boolean!, $skipProcedure: Boolean!) {
        planning {
          __typename
          ... on PlanningSnapshot {
            goals {
              ...GoalRow_goal
            }
          }
          ... on GoalStoreUnavailable {
            reason
            resetStep
          }
        }
      }

      fragment GoalRow_goal on Goal {
        id
        goalId
        title
        procedure @skip(if: $skipProcedure)
        phase { kind resumePhase }
        measure {
          __typename
          ... on GoalDoneWhenMeasure { condition }
        }
        criterionReview @include(if: $withReview) { __typename }
      }|}
  in
  let json =
    exec_ok ~config
      ~operation_name:"RelayPlanningQuery"
      ~variables_json:
        (`Assoc
          [ ("withReview", `Bool true)
          ; ("skipProcedure", `Bool true)
          ])
      query
  in
  let open Yojson.Safe.Util in
  let goals =
    json |> member "data" |> member "planning" |> member "goals" |> to_list
  in
  Alcotest.(check int) "1 relay goal" 1 (List.length goals);
  let row = List.hd goals in
  Alcotest.(check string) "goalId" "goal-relay" (row |> member "goalId" |> to_string);
  Alcotest.(check bool) "procedure skipped" true (row |> member "procedure" = `Null);
  Alcotest.(check string)
    "criterionReview included" "GoalCriterionReviewUnchecked"
    (row |> member "criterionReview" |> member "__typename" |> to_string)

(* 8. Query.goals returns GoalsSnapshot with linked tasks, summary, and lazy activity. *)
let test_goals_snapshot_and_linked_tasks () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Goal links pass"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-links"
         ~title:"Linked Goal" ~measure ~procedure:"Link a task" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let task_res =
    match
      Workspace.add_task_with_result config ~goal_id:"goal-links"
        ~title:"Implement Query.goals" ~description:"GraphQL trunk 2" ~priority:1
    with
    | Ok v -> v
    | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
  in
  let query =
    {|{
        goals {
          __typename
          ... on GoalsSnapshot {
            pendingApprovalsTotal
            rollup { activeCount }
            goals {
              goalId
              title
              linkedTaskSummary {
                total done open terminal awaitingVerification cancelled unassigned
              }
              tasks {
                taskId
                title
                priority
                lifecycle {
                  __typename
                  ... on TaskTodo { todo }
                }
              }
              pendingApprovalCount
              linkedKeeperNames
              activity {
                __typename
                ... on GoalActivityObserved {
                  source
                  lastActivityAt
                  stagnationSeconds
                }
              }
            }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let snap = exec_ok ~config query |> member "data" |> member "goals" in
  Alcotest.(check string) "typename" "GoalsSnapshot"
    (snap |> member "__typename" |> to_string);
  Alcotest.(check int) "pendingApprovalsTotal" 0
    (snap |> member "pendingApprovalsTotal" |> to_int);
  let row = snap |> member "goals" |> to_list |> List.hd in
  Alcotest.(check string) "goalId" "goal-links"
    (row |> member "goalId" |> to_string);
  let summary = row |> member "linkedTaskSummary" in
  Alcotest.(check int) "summary.total" 1 (summary |> member "total" |> to_int);
  Alcotest.(check int) "summary.open" 1 (summary |> member "open" |> to_int);
  Alcotest.(check int) "summary.unassigned" 1
    (summary |> member "unassigned" |> to_int);
  let lt = row |> member "tasks" |> to_list |> List.hd in
  Alcotest.(check string) "linked taskId" task_res.task_id
    (lt |> member "taskId" |> to_string);
  Alcotest.(check string) "linked task title" "Implement Query.goals"
    (lt |> member "title" |> to_string);
  Alcotest.(check int) "linked task priority" 1
    (lt |> member "priority" |> to_int);
  Alcotest.(check string) "linked task lifecycle typename" "TaskTodo"
    (lt |> member "lifecycle" |> member "__typename" |> to_string);
  let activity = row |> member "activity" in
  Alcotest.(check string) "activity observed" "GoalActivityObserved"
    (activity |> member "__typename" |> to_string);
  Alcotest.(check bool) "stagnationSeconds non-negative" true
    (activity |> member "stagnationSeconds" |> to_int >= 0)

(* A Goal's Keepers are the Keepers that hold its tasks: not a Keeper without
   one, and not a holder that is no Keeper. *)
let test_goal_names_the_keepers_that_hold_its_tasks () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Holders are named"))
  in
  (match
     Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
       ~id:"goal-held" ~title:"Held Goal" ~measure ~procedure:"Hold tasks" ~priority:1 ()
   with
  | Ok _ -> ()
  | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  List.iter
    (fun keeper ->
      let meta =
        ok_or_fail "Keeper meta"
          (Masc_test_deps.meta_of_json_fixture (`Assoc [ ("name", `String keeper) ]))
      in
      ok_or_fail "Keeper snapshot" (Masc.Keeper_meta_store.replace_snapshot config meta))
    [ "holder"; "bystander" ];
  List.iter
    (fun agent_name ->
      let task =
        match
          Workspace.add_task_with_result config ~goal_id:"goal-held"
            ~title:("Held by " ^ agent_name) ~description:"" ~priority:1
        with
        | Ok task -> task
        | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
      in
      match Workspace.claim_task_r config ~agent_name ~task_id:task.task_id () with
      | Ok _ -> ()
      | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err))
    [ "holder"; "visitor" ];
  (* Decision rows of a later time than any Task or Goal here. The bystander's
     is the newest and must not count. *)
  List.iter
    (fun (keeper, ts_unix, turn_id) ->
      let path = Masc.Keeper_types_support.keeper_decision_log_path config keeper in
      Fs_compat.mkdir_p (Filename.dirname path);
      write_raw path
        (Yojson.Safe.to_string
           (`Assoc [ ("ts_unix", `Float ts_unix); ("turn_id", `Int turn_id) ])
         ^ "\n"))
    [ ("holder", 4_102_444_800.0, 7); ("bystander", 4_133_980_800.0, 9) ];
  let open Yojson.Safe.Util in
  let read_goal () =
    exec_ok ~config
      {|{ goals { ... on GoalsSnapshot { goals {
            linkedKeeperNames linkedTaskSummary { total unassigned }
            activity { __typename ... on GoalActivityObserved {
              source lastActivityAt latestKeeperRef latestTurnRef } } } } } }|}
    |> member "data" |> member "goals" |> member "goals" |> to_list |> List.hd
  in
  let row = read_goal () in
  Alcotest.(check (list string)) "only the Keeper that holds a task" [ "holder" ]
    (row |> member "linkedKeeperNames" |> to_list |> List.map to_string);
  Alcotest.(check int) "both tasks are linked" 2
    (row |> member "linkedTaskSummary" |> member "total" |> to_int);
  Alcotest.(check string) "activity is observed" "GoalActivityObserved"
    (row |> member "activity" |> member "__typename" |> to_string);
  let activity = row |> member "activity" in
  Alcotest.(check (triple string string string))
    "the last activity is the holder's newest decision"
    ("RUNTIME", "2100-01-01T00:00:00Z", "holder")
    ( activity |> member "source" |> to_string
    , activity |> member "lastActivityAt" |> to_string
    , activity |> member "latestKeeperRef" |> to_string );
  Alcotest.(check int) "with the turn that decided" 7
    (activity |> member "latestTurnRef" |> to_int);
  (* A tool call's row counts too, but its [turn] is the place of the call in
     the run and not a Keeper turn. *)
  write_raw
    (Masc.Keeper_types_support.keeper_decision_log_path config "holder")
    {|{"event":"tool_exec","ts_unix":4102444860.0,"turn":2}
|};
  let activity = read_goal () |> member "activity" in
  Alcotest.(check string) "a tool call is activity" "2100-01-01T00:01:00Z"
    (activity |> member "lastActivityAt" |> to_string);
  Alcotest.(check bool) "its turn is not given" true
    (activity |> member "latestTurnRef" = `Null);
  let receipts = Masc.Keeper_types_support.keeper_execution_receipt_store config "holder" in
  let ended_at = "ended_at", `String "2100-01-01T00:01:00.2509Z" in
  Dated_jsonl.append receipts (`Assoc [ended_at; "turn_count", `Int 6; "turn_count", `Int 8]);
  let activity = read_goal () |> member "activity" in
  Alcotest.(check string) "the receipt keeps its own timestamp"
    "2100-01-01T00:01:00.2509Z" (activity |> member "lastActivityAt" |> to_string);
  Alcotest.(check bool) "an ambiguous receipt cannot name a turn" true
    (activity |> member "latestTurnRef" = `Null);
  write_raw
    (Masc.Keeper_types_support.keeper_decision_log_path config "holder")
    {|{"event":"turn","ts_unix":4102444860.251,"turn_id":10}
{"event":"tool_exec","ts_unix":1e18}
|};
  let activity = read_goal () |> member "activity" in
  Alcotest.(check int) "the later fraction wins over the receipt" 10
    (activity |> member "latestTurnRef" |> to_int);
  Alcotest.(check string) "the displayed time comes from the winning turn"
    "2100-01-01T00:01:00.251Z" (activity |> member "lastActivityAt" |> to_string);
  let later = "ended_at", `String "2100-01-02T00:00:00Z" in
  Dated_jsonl.append receipts (`Assoc [later; later; "turn_count", `Int 12]);
  let activity = read_goal () |> member "activity" in
  Alcotest.(check int) "a repeated receipt timestamp is not evidence" 10
    (activity |> member "latestTurnRef" |> to_int)

(* 9. Corrupt primary goal_task_links.json yields GoalTaskLinksUnavailable while
      still returning core Goal rows in the same single GraphQL response. *)
let test_goals_task_links_unavailable_preserves_goals () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Stay readable"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:"goal-core"
         ~title:"Core Goal" ~measure ~procedure:"Keep reading" ~priority:2 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let links_path = Workspace_goal_index.goal_task_links_path config in
  Fs_compat.mkdir_p (Filename.dirname links_path);
  write_raw links_path "{corrupt-links";
  let query =
    {|{
        goals {
          __typename
          ... on GoalTaskLinksUnavailable {
            detail
            goals { goalId title phase { kind } }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let body = exec_ok ~config query |> member "data" |> member "goals" in
  Alcotest.(check string) "typename" "GoalTaskLinksUnavailable"
    (body |> member "__typename" |> to_string);
  Alcotest.(check bool) "non-empty detail" true
    (String.length (body |> member "detail" |> to_string) > 0);
  let rows = body |> member "goals" |> to_list in
  Alcotest.(check int) "core goal preserved" 1 (List.length rows);
  Alcotest.(check string) "core goalId" "goal-core"
    (List.hd rows |> member "goalId" |> to_string)

(* 10. Corrupt goals.json returns GoalStoreUnavailable on Query.goals. *)
let test_goals_store_unavailable () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let path = Goal_store.goals_path config in
  write_raw path "{not-json";
  let open Yojson.Safe.Util in
  let body =
    exec_ok ~config
      "{ goals { __typename ... on GoalStoreUnavailable { reason resetStep } } }"
    |> member "data" |> member "goals"
  in
  Alcotest.(check string) "typename" "GoalStoreUnavailable"
    (body |> member "__typename" |> to_string);
  Alcotest.(check string) "reason" "NOT_JSON"
    (body |> member "reason" |> to_string)

(* Goal.measurement reads the latest measurement of the current criterion and
   names its evidence as one EvidenceReference member. *)
let measurement_goal config ~id ~condition =
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label condition))
  in
  match
    Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id ~title:id
      ~measure ~procedure:"Count the rows" ~priority:1 ()
  with
  | Ok (goal, _, _) -> goal
  | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)

let record_goal_measurement config (goal : Goal_store.goal) ~evidence =
  match
    Goal_measurement.record config ~goal_id:goal.id
      ~criterion_revision:goal.criterion_revision ~observed_value:"3" ~evidence
      ~actor:(Goal_event_row.Keeper "keeper-a")
  with
  | Ok _ -> ()
  | Error err -> Alcotest.fail (Goal_measurement.error_to_string err)

(* goalId -> Goal.measurement, read in one request that must carry no errors. *)
let goal_measurements config =
  let open Yojson.Safe.Util in
  let body =
    exec_ok ~config
      {|{
          goals {
            __typename
            ... on GoalsSnapshot {
              goals {
                goalId
                measurement {
                  __typename
                  ... on GoalMeasurementReported {
                    measurementId
                    criterionRevision
                    observedValue
                    actor
                    recordedAt
                    evidence {
                      __typename
                      ... on EvidenceArtifact { reference path }
                      ... on EvidenceNote { reference text }
                      ... on EvidenceBoardPost { reference postId }
                      ... on EvidenceTask { reference taskId }
                    }
                  }
                  ... on GoalMeasurementNotRecorded { criterionRevision }
                  ... on GoalMeasurementUnavailable { reason detail }
                }
              }
            }
          }
        }|}
  in
  Alcotest.(check string) "no GraphQL errors" "null"
    (body |> member "errors" |> Yojson.Safe.to_string);
  let goals = body |> member "data" |> member "goals" in
  Alcotest.(check string) "goals typename" "GoalsSnapshot"
    (goals |> member "__typename" |> to_string);
  goals |> member "goals" |> to_list
  |> List.map (fun row ->
         (row |> member "goalId" |> to_string, row |> member "measurement"))

let measurement_of rows goal_id =
  match List.assoc_opt goal_id rows with
  | Some measurement -> measurement
  | None -> Alcotest.failf "Goal %s is not in the snapshot" goal_id

let test_goal_measurement_evidence_forms () =
  with_workspace @@ fun ~base_path:_ ~config ->
  (* Goal id, stored evidence, union member, member field, field value. *)
  let cases =
    [ ("goal-artifact", "artifact:reports/rows.txt", "EvidenceArtifact", "path",
       "reports/rows.txt")
    ; ("goal-note", "note:counted by hand", "EvidenceNote", "text",
       "counted by hand")
    ; ("goal-board", "board:post-17", "EvidenceBoardPost", "postId", "post-17")
    ; ("goal-task", "task:task-7", "EvidenceTask", "taskId", "task-7")
    ]
  in
  let revisions =
    List.map
      (fun (goal_id, evidence, _, _, _) ->
        let goal = measurement_goal config ~id:goal_id ~condition:goal_id in
        record_goal_measurement config goal ~evidence;
        (goal_id, goal.criterion_revision))
      cases
  in
  let rows = goal_measurements config in
  let open Yojson.Safe.Util in
  List.iter
    (fun (goal_id, reference, member_name, field, value) ->
      let measurement = measurement_of rows goal_id in
      let check label expected json =
        Alcotest.(check string) (goal_id ^ " " ^ label) expected (to_string json)
      in
      check "reported" "GoalMeasurementReported" (member "__typename" measurement);
      check "criterionRevision" (List.assoc goal_id revisions)
        (member "criterionRevision" measurement);
      check "observedValue" "3" (member "observedValue" measurement);
      check "actor" "keeper-a" (member "actor" measurement);
      Alcotest.(check bool) (goal_id ^ " measurementId") true
        (to_string (member "measurementId" measurement) <> "");
      Alcotest.(check bool) (goal_id ^ " recordedAt") true
        (to_string (member "recordedAt" measurement) <> "");
      let evidence = member "evidence" measurement in
      check "member" member_name (member "__typename" evidence);
      check "reference" reference (member "reference" evidence);
      check field value (member field evidence))
    cases

let test_goal_measurement_of_an_earlier_criterion_is_not_recorded () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let goal =
    measurement_goal config ~id:"goal-revised" ~condition:"Rows are counted"
  in
  record_goal_measurement config goal ~evidence:"note:first count";
  let revised =
    match
      Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id:goal.id
        ~measure:
          (Goal_measure.done_when
             ~condition:
               (ok_or_fail "cond"
                  (Goal_measure.make_label "Rows are counted twice")))
        ()
    with
    | Ok (goal, _, _) -> goal
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  Alcotest.(check bool) "the criterion revision moved" false
    (String.equal goal.criterion_revision revised.criterion_revision);
  (match Goal_measurement.load config with
   | Ok [ row ] ->
       Alcotest.(check string) "the stored row keeps the earlier revision"
         goal.criterion_revision row.Goal_measurement.criterion_revision
   | Ok rows -> Alcotest.failf "expected one stored row, got %d" (List.length rows)
   | Error reason -> Alcotest.fail reason);
  let open Yojson.Safe.Util in
  let measurement = measurement_of (goal_measurements config) goal.id in
  Alcotest.(check string) "typename" "GoalMeasurementNotRecorded"
    (measurement |> member "__typename" |> to_string);
  Alcotest.(check string) "names the current revision"
    revised.criterion_revision
    (measurement |> member "criterionRevision" |> to_string)

(* The store refuses a row whose evidence has no readable form, so such a row
   makes the whole store unreadable. *)
let test_goal_measurement_unreadable_store () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let goal =
    measurement_goal config ~id:"goal-unread" ~condition:"Rows are counted"
  in
  let contains_substr ~needle haystack =
    let nlen = String.length needle in
    let hlen = String.length haystack in
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    nlen = 0 || loop 0
  in
  let open Yojson.Safe.Util in
  let unavailable label expected_reason =
    let measurement = measurement_of (goal_measurements config) goal.id in
    Alcotest.(check string) (label ^ " typename") "GoalMeasurementUnavailable"
      (measurement |> member "__typename" |> to_string);
    Alcotest.(check string) (label ^ " reason kind") expected_reason
      (measurement |> member "reason" |> to_string);
    measurement |> member "detail" |> to_string
  in
  write_raw (Goal_measurement.path config) "not JSON";
  Alcotest.(check bool) "not JSON names the parse failure" true
    (contains_substr ~needle:"invalid JSON" (unavailable "not JSON" "SOURCE_UNAVAILABLE"));
  write_raw (Goal_measurement.path config)
    (Yojson.Safe.to_string
       (`Assoc
          [ ("version", `Int 1)
          ; ( "measurements",
              `List
                [ `Assoc
                    [ ("id", `String "m-1")
                    ; ("goal_id", `String goal.id)
                    ; ("criterion_revision", `String goal.criterion_revision)
                    ; ("observed_value", `String "3")
                    ; ("evidence", `String "counted by hand")
                    ; ("actor", `String "keeper-a")
                    ; ("recorded_at", `String "2026-12-08T00:00:00Z")
                    ]
                ] )
          ]));
  Alcotest.(check bool) "unresolvable evidence names the accepted forms" true
    (contains_substr ~needle:"evidence must be one of"
       (unavailable "unresolvable evidence" "SOURCE_UNAVAILABLE"))

(* 11. Multi-account RBAC: Player is denied on Query.goals while Worker is allowed. *)
let test_goals_player_denied_worker_allowed () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let open Yojson.Safe.Util in
  let ok_resp = exec_ok ~config ~caller:worker "{ goals { __typename } }" in
  Alcotest.(check string) "worker allowed" "GoalsSnapshot"
    (ok_resp |> member "data" |> member "goals" |> member "__typename"
     |> to_string);
  let denied = exec_ok ~config ~caller:player "{ goals { __typename } }" in
  let errs = denied |> member "errors" |> to_list in
  Alcotest.(check bool) "player denied on Query.goals" true
    (List.length errs >= 1)

(* 12. Query.keeperGroups normalizes and sorts groups (null last), preserves
       literal names like "General"/"ungrouped", includes declarations missing
       instructions, retains unreadable names in configuredKeeperNames, and
       reflects deletion immediately. *)
let test_keeper_groups_snapshot_semantics () =
  with_workspace @@ fun ~base_path ~config ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  let query =
    "{ keeperGroups { __typename ... on KeeperGroupsSnapshot { groups { name keepers } configuredKeeperNames } } }"
  in
  let open Yojson.Safe.Util in
  let read_snapshot () =
    exec_ok ~config ~allow_mutations:false query
    |> member "data" |> member "keeperGroups"
  in
  let decode_groups snap =
    snap |> member "groups" |> to_list
    |> List.map (fun row ->
           ( row |> member "name" |> to_string_option
           , row |> member "keepers" |> to_list |> List.map to_string ))
  in
  let decode_names snap =
    snap |> member "configuredKeeperNames" |> to_list |> List.map to_string
  in
  let empty = read_snapshot () in
  Alcotest.(check (list (pair (option string) (list string))))
    "empty groups" [] (decode_groups empty);
  Alcotest.(check (list string))
    "empty configuredKeeperNames" [] (decode_names empty);
  let write_keeper file content =
    write_raw (Filename.concat keepers_dir file) content
  in
  write_keeper "keeper-z.toml"
    "[keeper]\nname = \"keeper-z\"\ngroup = \"  zeta  \"\ninstructions = \"hi\"\n";
  write_keeper "keeper-a2.toml"
    "[keeper]\nname = \"keeper-a2\"\ngroup = \"alpha\"\ninstructions = \"hi\"\n";
  write_keeper "keeper-a1.toml"
    "[keeper]\nname = \"keeper-a1\"\ngroup = \"alpha\"\n";
  write_keeper "keeper-general.toml"
    "[keeper]\nname = \"keeper-general\"\ngroup = \"General\"\n";
  write_keeper "keeper-explicit.toml"
    "[keeper]\nname = \"keeper-explicit\"\ngroup = \"ungrouped\"\n";
  write_keeper "keeper-blank.toml"
    "[keeper]\nname = \"keeper-blank\"\ngroup = \"   \"\n";
  write_keeper "keeper-none.toml"
    "[keeper]\nname = \"keeper-none\"\n";
  write_keeper "unreadable.toml" "[keeper\n";
  let populated = read_snapshot () in
  Alcotest.(check (list (pair (option string) (list string))))
    "sorted named groups with explicit null group last"
    [ (Some "General", [ "keeper-general" ])
    ; (Some "alpha", [ "keeper-a1"; "keeper-a2" ])
    ; (Some "ungrouped", [ "keeper-explicit" ])
    ; (Some "zeta", [ "keeper-z" ])
    ; (None, [ "keeper-blank"; "keeper-none" ])
    ]
    (decode_groups populated);
  Alcotest.(check (list string))
    "configuredKeeperNames retains unreadable declaration"
    [ "keeper-a1"
    ; "keeper-a2"
    ; "keeper-blank"
    ; "keeper-explicit"
    ; "keeper-general"
    ; "keeper-none"
    ; "keeper-z"
    ; "unreadable"
    ]
    (decode_names populated);
  Unix.unlink (Filename.concat keepers_dir "keeper-z.toml");
  let after_delete = read_snapshot () in
  Alcotest.(check bool)
    "deleted keeper group disappears immediately" false
    (List.exists
       (fun (name, _) -> Option.equal String.equal name (Some "zeta"))
       (decode_groups after_delete));
  Alcotest.(check bool)
    "deleted keeper name disappears immediately" false
    (List.mem "keeper-z" (decode_names after_delete))

(* 13. Multi-account RBAC: Player is denied on Query.keeperGroups while Worker is allowed. *)
let test_keeper_groups_player_denied_worker_allowed () =
  with_workspace @@ fun ~base_path ~config ->
  mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let open Yojson.Safe.Util in
  let ok_resp =
    exec_ok ~config ~caller:worker
      "{ keeperGroups { __typename ... on KeeperGroupsSnapshot { groups { name keepers } configuredKeeperNames } } }"
  in
  Alcotest.(check (list string))
    "worker allowed on Query.keeperGroups" []
    (ok_resp |> member "data" |> member "keeperGroups"
     |> member "configuredKeeperNames" |> to_list |> List.map to_string);
  let denied =
    exec_ok ~config ~caller:player
      "{ keeperGroups { __typename } }"
  in
  let errs = denied |> member "errors" |> to_list in
  Alcotest.(check bool)
    "player denied on Query.keeperGroups" true
    (List.length errs >= 1)

(* 14. Query.verificationRuns resolves running & completed runs and renders all
       Tool_result.disposition and infrastructure_stage enum values as non-null
       uppercase strings (catching graphql 0.14.0 physical-equality traps). *)
let test_verification_runs_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let module Vrr = Masc.Verification_run_registry in
  let reg = Vrr.global () in
  let make_tool name disposition : Vrr.tool_observation =
    {
      tool_name = name;
      input = `Assoc [ ("arg", `String name) ];
      disposition;
      output_excerpt = "ok-" ^ name;
      output_truncated = false;
      duration_ms = 12.5;
      finished_at = 1700000010.0;
    }
  in
  Vrr.register_running reg ~verification_id:"gql-vr-running"
    ~task_id:"task-r" ~producer:"keeper-a" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-1" ~started_at:1700000001.0;
  Vrr.register_running reg ~verification_id:"gql-vr-infra-prep"
    ~task_id:"task-p" ~producer:"keeper-b" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-2" ~started_at:1700000002.0;
  Vrr.mark_completed reg ~verification_id:"gql-vr-infra-prep"
    ~outcome:
      (Vrr.Infrastructure_unavailable
         { stage = Vrr.Review_preparation; detail = "prep down" })
    ~tools:
      [ make_tool "t-completed" (Tool_result.Completed ())
      ; make_tool "t-deferred" (Tool_result.Deferred ())
      ; make_tool "t-failed" (Tool_result.Failed ())
      ]
    ~evaluator_runtime:"codex:gpt-5" ~elapsed_s:3.25 ();
  Vrr.register_running reg ~verification_id:"gql-vr-infra-lookup"
    ~task_id:"task-l" ~producer:"keeper-c" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-3" ~started_at:1700000003.0;
  Vrr.mark_completed reg ~verification_id:"gql-vr-infra-lookup"
    ~outcome:
      (Vrr.Infrastructure_unavailable
         { stage = Vrr.Lookup_surface; detail = "lookup down" })
    ~tools:[] ~elapsed_s:1.5 ();
  let query =
    {|{
        verificationRuns {
          __typename
          ... on VerificationRunsSnapshot {
          generatedAt
          runs {
            verificationId
            taskId
            producer
            authorityKind
            authorityActor
            startedAt
            state {
              __typename
              ... on VerificationRunRunning { running }
              ... on VerificationRunCompleted {
                evaluatorRuntime
                elapsedSeconds
                tools {
                  toolName
                  inputJson
                  disposition
                  outputExcerpt
                  outputTruncated
                  durationMs
                  finishedAt
                }
                outcome {
                  __typename
                  ... on VerificationOutcomeInfrastructureUnavailable {
                    stage
                    detail
                  }
                }
              }
            }
          }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let snap =
    exec_ok ~config ~allow_mutations:false query
    |> member "data" |> member "verificationRuns"
  in
  Alcotest.(check bool) "generatedAt non-empty" true
    (String.length (snap |> member "generatedAt" |> to_string) > 0);
  let runs = snap |> member "runs" |> to_list in
  let find_run vid =
    match
      List.find_opt
        (fun r -> String.equal (r |> member "verificationId" |> to_string) vid)
        runs
    with
    | Some r -> r
    | None -> Alcotest.failf "missing verification run %s" vid
  in
  let running_state = find_run "gql-vr-running" |> member "state" in
  Alcotest.(check string) "running typename" "VerificationRunRunning"
    (running_state |> member "__typename" |> to_string);
  Alcotest.(check bool) "running flag" true
    (running_state |> member "running" |> to_bool);
  let prep_state = find_run "gql-vr-infra-prep" |> member "state" in
  Alcotest.(check string) "completed typename" "VerificationRunCompleted"
    (prep_state |> member "__typename" |> to_string);
  Alcotest.(check (option string)) "evaluatorRuntime" (Some "codex:gpt-5")
    (prep_state |> member "evaluatorRuntime" |> to_string_option);
  let prep_outcome = prep_state |> member "outcome" in
  Alcotest.(check string) "stage REVIEW_PREPARATION" "REVIEW_PREPARATION"
    (prep_outcome |> member "stage" |> to_string);
  let dispositions =
    prep_state |> member "tools" |> to_list
    |> List.map (fun t -> t |> member "disposition" |> to_string)
  in
  Alcotest.(check (list string)) "all 3 tool dispositions non-null uppercase"
    [ "COMPLETED"; "DEFERRED"; "FAILED" ] dispositions;
  let first_input_json =
    prep_state |> member "tools" |> to_list |> List.hd |> member "inputJson"
    |> to_string
  in
  Alcotest.(check string) "inputJson serialized"
    {|{"arg":"t-completed"}|} first_input_json;
  let lookup_outcome =
    find_run "gql-vr-infra-lookup" |> member "state" |> member "outcome"
  in
  Alcotest.(check string) "stage LOOKUP_SURFACE" "LOOKUP_SURFACE"
    (lookup_outcome |> member "stage" |> to_string)

(* 15. Query.goalVerificationRuns returns both GoalVerificationReviewRun
       (reusing GoalCriterion, both evaluated verdict decisions) and
       GoalVerificationScanSkipped (reusing GoalStoreUnavailable). *)
let test_goal_verification_runs_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let module Gvrr = Masc.Goal_verification_run_registry in
  let reg = Gvrr.global () in
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Proof holds"))
  in
  let criterion =
    Goal_store.Criterion
      {
        revision = "rev-1";
        title = "Ship typed reads";
        measure;
        procedure = "Check schema";
      }
  in
  Gvrr.register_running reg ~run_id:"gql-gvr-approved" ~goal_id:"goal-1"
    ~request_id:"req-1" ~criterion ~review_kind:Gvrr.Proof
    ~authority_actor:"goal-verifier" ~started_at:1700000100.0;
  Gvrr.mark_completed reg ~run_id:"gql-gvr-approved" ~outcome:Gvrr.Committed
    ~evaluated_verdict:(Some (Gvrr.Approved { reason = "evidence verified" }))
    ~tools:[] ~evaluator_runtime:"claude:sonnet" ~elapsed_s:4.0 ();
  Gvrr.register_running reg ~run_id:"gql-gvr-rejected" ~goal_id:"goal-2"
    ~request_id:"req-2" ~criterion ~review_kind:Gvrr.Proof
    ~authority_actor:"goal-verifier" ~started_at:1700000101.0;
  Gvrr.mark_completed reg ~run_id:"gql-gvr-rejected"
    ~outcome:(Gvrr.Deferred { detail = "retry later" })
    ~evaluated_verdict:(Some (Gvrr.Rejected { reason = "missing proof" }))
    ~tools:[] ~elapsed_s:2.0 ();
  Gvrr.record_scan_skipped reg ~run_id:"gql-gvr-skipped"
    ~started_at:1700000102.0
    ~unavailable:
      {
        Goal_store.file = "goals.json";
        reason =
          Goal_store.Schema_rejected { field = "status"; detail = "forbidden" };
        mirror =
          Goal_store.Mirror_decodes
            { goal_count = 2; updated_at = "2026-12-07T00:00:00Z" };
        reset_step = Goal_store.Repair_field "status";
      };
  let query =
    {|{
        goalVerificationRuns {
          generatedAt
          rows {
            __typename
            ... on GoalVerificationReviewRun {
              runId
              goalId
              requestId
              reviewKind
              authorityActor
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
              state {
                __typename
                ... on GoalVerificationRunCompleted {
                  evaluatedVerdict { decision reason }
                  outcome {
                    __typename
                    ... on GoalVerificationOutcomeCommitted { committed }
                    ... on GoalVerificationOutcomeDeferred { detail }
                  }
                }
              }
            }
            ... on GoalVerificationScanSkipped {
              runId
              startedAt
              unavailable {
                reason
                field
                file
                mirror { status goalCount }
                resetStep
              }
            }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let rows =
    exec_ok ~config ~allow_mutations:false query
    |> member "data" |> member "goalVerificationRuns" |> member "rows"
    |> to_list
  in
  let find_row rid =
    match
      List.find_opt
        (fun r -> String.equal (r |> member "runId" |> to_string) rid)
        rows
    with
    | Some r -> r
    | None -> Alcotest.failf "missing goal verification row %s" rid
  in
  let approved = find_row "gql-gvr-approved" in
  Alcotest.(check string) "review typename" "GoalVerificationReviewRun"
    (approved |> member "__typename" |> to_string);
  Alcotest.(check string) "reviewKind PROOF" "PROOF"
    (approved |> member "reviewKind" |> to_string);
  Alcotest.(check string) "criterion title" "Ship typed reads"
    (approved |> member "criterion" |> member "title" |> to_string);
  Alcotest.(check string) "verdict APPROVED" "APPROVED"
    (approved |> member "state" |> member "evaluatedVerdict"
     |> member "decision" |> to_string);
  Alcotest.(check bool) "committed flag" true
    (approved |> member "state" |> member "outcome" |> member "committed"
     |> to_bool);
  let rejected = find_row "gql-gvr-rejected" in
  Alcotest.(check string) "verdict REJECTED" "REJECTED"
    (rejected |> member "state" |> member "evaluatedVerdict"
     |> member "decision" |> to_string);
  Alcotest.(check string) "deferred detail" "retry later"
    (rejected |> member "state" |> member "outcome" |> member "detail"
     |> to_string);
  let skipped = find_row "gql-gvr-skipped" in
  Alcotest.(check string) "skipped typename" "GoalVerificationScanSkipped"
    (skipped |> member "__typename" |> to_string);
  Alcotest.(check string) "unavailable reason" "SCHEMA_REJECTED"
    (skipped |> member "unavailable" |> member "reason" |> to_string);
  Alcotest.(check (option string)) "unavailable field" (Some "status")
    (skipped |> member "unavailable" |> member "field" |> to_string_option);
  Alcotest.(check string) "unavailable mirror status" "MIRROR_DECODES"
    (skipped |> member "unavailable" |> member "mirror" |> member "status"
     |> to_string);
  Alcotest.(check (option int)) "unavailable mirror goalCount" (Some 2)
    (skipped |> member "unavailable" |> member "mirror" |> member "goalCount"
     |> to_int_option)

let write_event_bus_contracts bus =
  let module Metrics = Masc.Otel_metric_store in
  let labels capacity =
    [ "bus", bus
    ; "purpose", "projection"
    ; "capacity", string_of_int capacity
    ; "overflow", "drop_oldest"
    ]
  in
  Metrics.set_gauge Metrics.metric_bus_subscribers ~labels:[ "bus", bus ] 3.;
  Metrics.set_gauge Metrics.metric_bus_subscriber_depth ~labels:(labels 16) 2.;
  Metrics.set_gauge Metrics.metric_bus_subscriber_depth ~labels:(labels 32) 4.;
  Metrics.inc_counter Metrics.metric_bus_subscriber_dropped
    ~labels:(List.rev (labels 16)) ~delta:0. ();
  Metrics.set_gauge Metrics.metric_agent_core_bus_capacity
    ~labels:(List.rev (labels 32)) 64.

let check_event_bus_contracts bus snapshot =
  let open Yojson.Safe.Util in
  let buses = snapshot |> member "eventBus" |> to_list in
  let row = List.find (fun row -> row |> member "bus" |> to_string = bus) buses in
  let contracts =
    row |> member "contracts" |> to_list
    |> List.map (fun c ->
           ( (c |> member "capacity" |> to_int, c |> member "depth" |> to_int)
           , ( c |> member "droppedTotal" |> to_int_option
             , c |> member "capacityTotal" |> to_int_option ) ))
  in
  Alcotest.(check (list (pair (pair int int) (pair (option int) (option int)))))
    "join all labels in any order and preserve zero, missing and contract order"
    [ (16, 2), (Some 0, None); (32, 4), (None, Some 64) ] contracts

(* 16. Query.runtimeObservables serves all sampled metric families, decimal-string store
       byte counts, partial/unavailable enum reasons, and RBAC denies Player. *)
let test_runtime_observables_query_and_coverage () =
  List.iter
    (fun (s : Otel_metrics.sample) ->
      Alcotest.(check bool)
        ("sample " ^ s.name ^ " is served")
        true
        (List.exists (String.equal s.name)
           Graphql_api.runtime_observable_served_metric_names))
    (Masc.Otel_runtime_observables.For_testing.samples ());
  with_workspace @@ fun ~base_path ~config ->
  let obs_root = Filename.concat base_path "obs-root" in
  let logs_dir = Filename.concat obs_root "logs" in
  let depth_segments = List.init 34 (fun _ -> "child") in
  let deepest_dir =
    List.fold_left Filename.concat (Filename.concat obs_root "telemetry")
      depth_segments
  in
  mkdir_p logs_dir;
  mkdir_p deepest_dir;
  write_raw (Filename.concat logs_dir "runtime.log") "1234567890";
  write_raw (Filename.concat deepest_dir "hidden") "x";
  let blob_link = Filename.concat obs_root "tool_blobs" in
  Unix.symlink logs_dir blob_link;
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists blob_link then Unix.unlink blob_link)
    (fun () ->
      Masc.Otel_runtime_observables.For_testing.reset_store_cache ();
      let before =
        exec_ok ~config ~allow_mutations:false
          "{ runtimeObservables { providerDiagnosticFailuresTotal } }" in
      let fields = Yojson.Safe.Util.(before |> member "data" |> member "runtimeObservables" |> to_assoc) in
      Alcotest.(check bool) "the provider counter is present but unobserved before startup" true
        (List.assoc_opt "providerDiagnosticFailuresTotal" fields = Some `Null);
      ignore
        (Masc.Otel_runtime_observables.For_testing.write_samples_to_store
           ~elapsed:(fun () -> 50.0) ~wall_time:(fun () -> 50.0)
           ~masc_root:obs_root ()
          : int);
      let bus = "runtime-observables-projection" in
      write_event_bus_contracts bus;
      let query =
        {|{
            runtimeObservables {
              lastWriteUnixtime
              ageSeconds
              consoleSink { queueDepth droppedTotal }
              transitionAudit { queueDepth }
              fd {
                open
                limit
                activeOperations { kind count }
                resourceErrors { kind error count }
              }
              stores {
                store
                observedAt
                read {
                  __typename
                  ... on RuntimeStoreComplete { bytes files }
                  ... on RuntimeStorePartial { observedBytes observedFiles reasons }
                  ... on RuntimeStoreMissing { missing }
                  ... on RuntimeStoreUnavailable { reason }
                }
              }
              eventBus {
                bus
                subscribers
                contracts { purpose capacity overflow depth droppedTotal capacityTotal }
              }
              pool { idle inflight reuseTotal evictTotal evictFailureTotal createTotal }
            }
          }|}
      in
      let open Yojson.Safe.Util in
      let snap =
        exec_ok ~config ~allow_mutations:false query
        |> member "data" |> member "runtimeObservables"
      in
      Alcotest.(check bool) "lastWriteUnixtime > 0" true
        ((snap |> member "lastWriteUnixtime" |> to_float) > 0.0);
      Alcotest.(check bool) "ageSeconds >= 0" true
        ((snap |> member "ageSeconds" |> to_float) >= 0.0);
      check_event_bus_contracts bus snap;
      let stores = snap |> member "stores" |> to_list in
      let find_store name =
        match
          List.find_opt
            (fun s -> String.equal (s |> member "store" |> to_string) name)
            stores
        with
        | Some s -> s |> member "read"
        | None -> Alcotest.failf "missing store %s" name
      in
      let logs_read = find_store "logs" in
      Alcotest.(check string) "logs complete" "RuntimeStoreComplete"
        (logs_read |> member "__typename" |> to_string);
      Alcotest.(check string) "logs bytes as decimal string" "10"
        (logs_read |> member "bytes" |> to_string);
      Alcotest.(check int) "logs files" 1
        (logs_read |> member "files" |> to_int);
      let telemetry_read = find_store "telemetry" in
      Alcotest.(check string) "telemetry partial" "RuntimeStorePartial"
        (telemetry_read |> member "__typename" |> to_string);
      Alcotest.(check string) "telemetry observedBytes string" "0"
        (telemetry_read |> member "observedBytes" |> to_string);
      Alcotest.(check (list string)) "telemetry reason DEPTH_LIMIT"
        [ "DEPTH_LIMIT" ]
        (telemetry_read |> member "reasons" |> to_list |> List.map to_string);
      let blobs_read = find_store "tool_blobs" in
      Alcotest.(check string) "tool_blobs unavailable" "RuntimeStoreUnavailable"
        (blobs_read |> member "__typename" |> to_string);
      Alcotest.(check string) "tool_blobs reason NOT_A_DIRECTORY"
        "NOT_A_DIRECTORY"
        (blobs_read |> member "reason" |> to_string);
      let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
      let player = { worker with Auth_gate.role = Masc_domain.Player } in
      List.iter
        (fun (label, q) ->
          let denied = exec_ok ~config ~caller:player q in
          let errs = denied |> member "errors" |> to_list in
          Alcotest.(check bool)
            ("player denied on Query." ^ label)
            true (List.length errs >= 1))
        [ ("verificationRuns", "{ verificationRuns { __typename } }")
        ; ("verificationRocq", "{ verificationRocq { generatedAt } }")
        ; ( "verificationRequests"
          , "{ verificationRequests(view: ALL) { truncated } }" )
        ; ("goalVerificationRuns", "{ goalVerificationRuns { generatedAt } }")
        ; ("runtimeObservables", "{ runtimeObservables { lastWriteUnixtime } }")
        ; ("dashboardShell", "{ dashboardShell { generatedAt } }")
        ])

(* 12. mcpClients sorts by name, preserves timestamp provenance (Agent_record vs
      Workspace_state), and resolves McpClient via Relay node(id:). *)
let test_mcp_clients_and_node_roundtrip () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let agents_dir = Workspace.agents_dir config in
  if not (Sys.file_exists agents_dir) then Unix.mkdir agents_dir 0o755;
  let meta : Masc_domain.agent_meta =
    {
      session_id = "sess-z";
      agent_type = "mcp";
      pid = None;
      hostname = None;
      tty = None;
      parent_task = None;
      keeper_name = Some "mcp-fixture-keeper";
      keeper_id = Some "keeper-1";
    }
  in
  let z_agent : Masc_domain.agent =
    {
      id = None;
      name = "z-agent";
      agent_type = "mcp";
      status = Masc_domain.Busy;
      capabilities = [ "code"; "review" ];
      current_task = Some "task-42";
      session_bound_at = "2026-12-07T09:00:00Z";
      last_seen = "2026-12-07T09:05:00Z";
      meta = Some meta;
    }
  in
  write_raw
    (Filename.concat agents_dir "z-agent.json")
    (Yojson.Safe.to_string (Masc_domain.agent_to_yojson z_agent));
  let ws_state = Workspace.read_state config in
  Workspace.write_state config
    { ws_state with Masc_domain.active_agents = [ "a-state-only" ] };
  let query =
    {|{
        mcpClients {
          generatedAt
          readFailures
          clients {
            id
            name
            agentType
            keeperName
            keeperId
            status
            source
            currentTask
            sessionBoundAt
            lastSeen
            capabilities
          }
        }
      }|}
  in
  let json = exec_ok ~config query in
  let open Yojson.Safe.Util in
  let snap = json |> member "data" |> member "mcpClients" in
  Alcotest.(check bool)
    "generatedAt non-empty" true
    (String.length (snap |> member "generatedAt" |> to_string) > 0);
  let clients = snap |> member "clients" |> to_list in
  let names = List.map (fun c -> c |> member "name" |> to_string) clients in
  Alcotest.(check (list string))
    "clients sorted ascending" [ "a-state-only"; "z-agent" ] names;
  let state_row = List.nth clients 0 in
  Alcotest.(check string)
    "state-only source" "WORKSPACE_STATE"
    (state_row |> member "source" |> to_string);
  Alcotest.(check bool)
    "state-only sessionBoundAt null" true
    (state_row |> member "sessionBoundAt" = `Null);
  Alcotest.(check bool)
    "state-only lastSeen null" true
    (state_row |> member "lastSeen" = `Null);
  let record_row = List.nth clients 1 in
  let expected_id =
    Graphql_node_ref.(encode (Mcp_client "z-agent"))
  in
  Alcotest.(check string) "record id" expected_id (record_row |> member "id" |> to_string);
  Alcotest.(check string) "record status" "BUSY" (record_row |> member "status" |> to_string);
  Alcotest.(check string) "record source" "AGENT_RECORD" (record_row |> member "source" |> to_string);
  Alcotest.(check string) "record keeperName" "mcp-fixture-keeper" (record_row |> member "keeperName" |> to_string);
  Alcotest.(check string) "record keeperId" "keeper-1" (record_row |> member "keeperId" |> to_string);
  Alcotest.(check string) "record currentTask" "task-42" (record_row |> member "currentTask" |> to_string);
  Alcotest.(check string)
    "record sessionBoundAt" "2026-12-07T09:00:00Z"
    (record_row |> member "sessionBoundAt" |> to_string);
  Alcotest.(check string)
    "record lastSeen" "2026-12-07T09:05:00Z"
    (record_row |> member "lastSeen" |> to_string);
  Alcotest.(check (list string))
    "record capabilities" [ "code"; "review" ]
    (record_row |> member "capabilities" |> to_list |> List.map to_string);
  let node_json =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String expected_id) ])
      {|query NodeMcp($id: ID!) {
          node(id: $id) {
            __typename
            id
            ... on McpClient { name status source }
          }
        }|}
  in
  let node = node_json |> member "data" |> member "node" in
  Alcotest.(check string) "node typename" "McpClient" (node |> member "__typename" |> to_string);
  Alcotest.(check string) "node name" "z-agent" (node |> member "name" |> to_string);
  Alcotest.(check string) "node status" "BUSY" (node |> member "status" |> to_string);
  let missing_id =
    Graphql_node_ref.(encode (Mcp_client "no-such-agent"))
  in
  let missing_json =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String missing_id) ])
      "query NodeMissing($id: ID!) { node(id: $id) { id } }"
  in
  Alcotest.(check bool)
    "missing McpClient node is null" true
    (missing_json |> member "data" |> member "node" = `Null);
  write_raw (Filename.concat agents_dir "private-agent.json") "{";
  let partial = exec_ok ~config query |> member "data" |> member "mcpClients" in
  let failures = partial |> member "readFailures" |> to_list |> List.map to_string in
  Alcotest.(check int) "one incomplete source" 1 (List.length failures);
  Alcotest.(check bool) "no private file path" false
    (List.exists (fun s -> String_util.contains_substring s "private-agent.json" || String_util.contains_substring s agents_dir) failures);
  Alcotest.(check bool) "the remaining node is still resolvable" true
    (partial |> member "clients" |> to_list
     |> List.exists (fun row -> member "id" row = `String expected_id));
  let read_node id =
    exec_ok ~config ~variables_json:(`Assoc [ "id", `String id ])
      "query RosterNode($id: ID!) { node(id: $id) { id } }"
  in
  Alcotest.(check bool) "existing client resolves despite a damaged neighbour" true
    (read_node expected_id |> member "data" |> member "node" |> member "id" = `String expected_id);
  let unavailable = read_node missing_id in
  Alcotest.(check (list string)) "incomplete lookup reports the source failure" failures
    (unavailable |> member "errors" |> to_list |> List.map (fun err -> member "message" err |> to_string));
  Alcotest.(check bool) "failed node is null" true
    (unavailable |> member "data" |> member "node" = `Null)

(* 9. cacheStats fails closed when reader is omitted, projects both union entry
      variants cleanly, and matches live Dashboard_cache.stats_snapshot. *)
let test_cache_stats_union_and_fail_closed () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let unconfigured = exec_ok ~config "{ cacheStats { entries } }" in
  Alcotest.(check bool)
    "unconfigured cacheStats fails closed with error" true
    (List.length (unconfigured |> member "errors" |> to_list) >= 1);
  let synthetic () : Graphql_api.cache_stats_snapshot =
    {
      entries = 2;
      fresh = 1;
      stale = 0;
      expired = 0;
      computing = 1;
      max_entries = 128;
      hits_total = 9;
      misses_total = 3;
      hit_ratio = 0.75;
      timeout_circuit_open = 1;
      timeout_circuit_tracked = 4;
      entries_truncated_to = 50;
      entry_details =
        [ Graphql_api.Cache_ready_entry
            {
              key = "shell:main";
              state = Graphql_api.Cache_fresh;
              ttl_remaining_ms = 12000;
              stale_remaining_ms = 60000;
            }
        ; Graphql_api.Cache_computing_entry
            {
              key = "tools:global";
              computing_for_ms = 450;
              has_stale_fallback = true;
            }
        ];
    }
  in
  let query =
    {|{
        cacheStats {
          entries
          fresh
          stale
          expired
          computing
          maxEntries
          hitsTotal
          missesTotal
          hitRatio
          timeoutCircuitOpen
          timeoutCircuitTracked
          entriesTruncatedTo
          entryDetails {
            __typename
            ... on DashboardCacheReadyEntry {
              key
              state
              ttlRemainingMs
              staleRemainingMs
            }
            ... on DashboardCacheComputingEntry {
              key
              computingForMs
              hasStaleFallback
            }
          }
        }
      }|}
  in
  let json = exec_ok ~config ~read_cache_stats:synthetic query in
  let stats = json |> member "data" |> member "cacheStats" in
  Alcotest.(check int) "entries" 2 (stats |> member "entries" |> to_int);
  Alcotest.(check int) "fresh" 1 (stats |> member "fresh" |> to_int);
  Alcotest.(check int) "computing" 1 (stats |> member "computing" |> to_int);
  Alcotest.(check int) "maxEntries" 128 (stats |> member "maxEntries" |> to_int);
  Alcotest.(check (float 0.0001)) "hitRatio" 0.75 (stats |> member "hitRatio" |> to_float);
  Alcotest.(check int) "entriesTruncatedTo" 50 (stats |> member "entriesTruncatedTo" |> to_int);
  let details = stats |> member "entryDetails" |> to_list in
  Alcotest.(check int) "2 entry details" 2 (List.length details);
  let d0 = List.nth details 0 in
  Alcotest.(check string) "ready typename" "DashboardCacheReadyEntry" (d0 |> member "__typename" |> to_string);
  Alcotest.(check string) "ready state" "FRESH" (d0 |> member "state" |> to_string);
  Alcotest.(check int) "ready ttl" 12000 (d0 |> member "ttlRemainingMs" |> to_int);
  let d1 = List.nth details 1 in
  Alcotest.(check string) "computing typename" "DashboardCacheComputingEntry" (d1 |> member "__typename" |> to_string);
  Alcotest.(check int) "computing ms" 450 (d1 |> member "computingForMs" |> to_int);
  Alcotest.(check bool) "hasStaleFallback" true (d1 |> member "hasStaleFallback" |> to_bool);
  let live_json =
    exec_ok ~config ~read_cache_stats:Dashboard_cache.stats_snapshot
      "{ cacheStats { maxEntries entriesTruncatedTo } }"
  in
  let live_stats = live_json |> member "data" |> member "cacheStats" in
  let legacy_stats = Dashboard_cache.stats () in
  Alcotest.(check int)
    "live maxEntries matches Dashboard_cache.stats"
    (legacy_stats |> member "max_entries" |> to_int)
    (live_stats |> member "maxEntries" |> to_int);
  Alcotest.(check int)
    "live entriesTruncatedTo matches Dashboard_cache.stats"
    (legacy_stats |> member "entries_truncated_to" |> to_int)
    (live_stats |> member "entriesTruncatedTo" |> to_int)

(* Query.personIntegrations answers with what [Person_integrations_view] reads
   from runtime.toml, behind its gate: a human Admin or
   Worker passes, a Player and a service are refused whatever they hold. *)
let person_integrations_toml =
  {|[runtime]
default = "main"

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000
|}

let test_setup_inventory_names_the_runtimes_of_an_account () =
  with_workspace @@ fun ~base_path ~config ->
  let config_path = Masc.Server_runtime_setup_actions.config_path ~base_path in
  mkdir_p (Filename.dirname config_path);
  write_raw config_path person_integrations_toml;
  let open Yojson.Safe.Util in
  let inventory =
    exec_ok ~config
      {|{ setupInventory {
            integrations { id configuredRuntimeIds }
            accountEmails { integrationId }
          } }|}
    |> member "data" |> member "setupInventory"
  in
  Alcotest.(check (list (pair string (list string))))
    "the account and the runtimes that call it"
    [ "claude_code", [ "claude_code.claude-sonnet-5" ] ]
    (inventory |> member "integrations" |> to_list
     |> List.map (fun row ->
       ( row |> member "id" |> to_string
       , row |> member "configuredRuntimeIds" |> to_list |> List.map to_string )));
  Alcotest.(check (list string)) "a login is looked up for the same account"
    [ "claude_code" ]
    (inventory |> member "accountEmails" |> to_list
     |> List.map (fun row -> row |> member "integrationId" |> to_string))

let test_person_integrations_query () =
  with_workspace @@ fun ~base_path ~config ->
  let config_path = Masc.Server_runtime_setup_actions.config_path ~base_path in
  mkdir_p (Filename.dirname config_path);
  write_raw config_path person_integrations_toml;
  let expected =
    match Masc.Person_integrations_view.load ~base_path with
    | Ok [ one ] -> one
    | Ok other ->
        Alcotest.failf "fixture should declare one integration, got %d"
          (List.length other)
    | Error detail -> Alcotest.failf "fixture runtime.toml should load: %s" detail
  in
  let query =
    {|{ personIntegrations {
          integrationId displayName connect
          models { model efforts thinkingSwitch }
          calls { __typename }
        } }|}
  in
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let answer = exec_ok ~config ~caller:worker query in
  Alcotest.(check bool) "a human Worker is admitted" true
    (member "errors" answer = `Null);
  let row =
    match answer |> member "data" |> member "personIntegrations" |> to_list with
    | [ row ] -> row
    | rows -> Alcotest.failf "expected one integration, got %d" (List.length rows)
  in
  Alcotest.(check string) "integrationId" expected.Masc.Person_integrations_view.integration_id
    (row |> member "integrationId" |> to_string);
  Alcotest.(check string) "displayName" "Claude Code"
    (row |> member "displayName" |> to_string);
  Alcotest.(check (list string)) "a Claude Code provider connects by login and by key"
    [ "LOGIN"; "KEY" ]
    (row |> member "connect" |> to_list |> List.map to_string);
  Alcotest.(check (list (triple string (option (list string)) bool)))
    "each model with what it takes of thinking"
    (List.map
       (fun (model : Masc.Person_integrations_view.model) ->
         ( model.model
         , Option.map (List.map Llm_provider.Reasoning_effort.to_string) model.efforts
         , model.thinking_switch ))
       expected.Masc.Person_integrations_view.models)
    (row |> member "models" |> to_list
     |> List.map (fun model ->
          ( model |> member "model" |> to_string
          , model |> member "efforts" |> to_option (fun efforts -> to_list efforts |> List.map to_string)
          , model |> member "thinkingSwitch" |> to_bool )));
  Alcotest.(check string) "calls names the member of the union"
    (match expected.Masc.Person_integrations_view.calls with
     | Masc.Person_integrations_view.Allowed -> "PersonIntegrationCallsAllowed"
     | Masc.Person_integrations_view.Refused _ -> "PersonIntegrationCallsRefused")
    (row |> member "calls" |> member "__typename" |> to_string);
  let admin = exec_ok ~config query in
  Alcotest.(check bool) "an Admin is admitted" true (member "errors" admin = `Null);
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let service =
    { worker with
      Auth_gate.principal =
        Authz_types.Principal.Service
          (id_or_fail "service_id" (Authz_types.Service_id.of_string "svc-gql-1"))
    }
  in
  List.iter
    (fun (label, caller) ->
      let denied = exec_ok ~config ~caller query in
      Alcotest.(check bool)
        (label ^ " is refused")
        true
        (List.length (denied |> member "errors" |> to_list) >= 1))
    [ ("a Player", player); ("a service", service) ]

(* Query.personalKeepers lists the Keepers the caller owns from the
   authorization state of the request. [of_owned] maps a Keeper the state
   holds, and the field refuses a caller who owns none and an entry point that
   supplied no state. *)
let test_personal_keepers_view_maps_owned () =
  let owner = id_or_fail "owner" (Authz_types.User_id.of_string "user-pk-1") in
  let turn_scope =
    { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
    ; channels =
        Authz_types.Channel_scope.only
          (Authz_types.Channel.Set.of_list
             Authz_types.Channel.[ Autonomous; Direct ])
    ; allowed_effects = Authz_types.Effect_scope.all
    }
  in
  let keeper ~engine ?runtime readers : Authz_keeper_state.keeper =
    { owner
    ; engine_name = id_or_fail "engine" (Authz_types.Engine_name.of_string engine)
    ; policy_id = id_or_fail "policy" (Authz_types.Policy_id.of_string "policy-pk-1")
    ; turn_scope
    ; runtime =
        Option.map
          (fun r -> id_or_fail "runtime" (Authz_types.Runtime_id.of_string r))
          runtime
    ; readers
    }
  in
  let keeper_id name = id_or_fail "keeper" (Authz_types.Keeper_id.of_string name) in
  let rows =
    Masc.Personal_keepers_view.of_owned
      [ ( keeper_id "alpha"
        , keeper ~engine:"kp-aaaa" Authz_keeper_event.Owner_only )
      ; ( keeper_id "beta"
        , keeper ~engine:"kp-bbbb" ~runtime:"claude-code-pk.claude-sonnet-5-5"
            Authz_keeper_event.Shared_pool )
      ]
  in
  Alcotest.(check (list (pair string (pair string (pair (option string) bool)))))
    "keeper id, engine name, latest runtime and readers, in the given order"
    [ ("alpha", ("kp-aaaa", (None, false)))
    ; ( "beta"
      , ( "kp-bbbb"
        , (Some "claude-code-pk.claude-sonnet-5-5", true) ) )
    ]
    (List.map
       (fun (k : Masc.Personal_keepers_view.keeper) ->
         ( k.Masc.Personal_keepers_view.keeper_id
         , ( k.Masc.Personal_keepers_view.engine_name
           , ( k.Masc.Personal_keepers_view.runtime_id
             , (match k.Masc.Personal_keepers_view.readers with
                | Authz_keeper_event.Owner_only -> false
                | Authz_keeper_event.Shared_pool -> true) ) ) ))
       rows)

let test_personal_keepers_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let query =
    {|{ personalKeepers { keeperId engineName runtimeId readers } }|}
  in
  let open Yojson.Safe.Util in
  let ask ?authz_state caller =
    let response =
      Graphql_api.handle_query ~config ~caller ?authz_state ~query ()
    in
    Yojson.Safe.from_string response.body
  in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let answer = ask ~authz_state:Authz_state.empty worker in
  Alcotest.(check bool) "a human Worker is admitted" true
    (member "errors" answer = `Null);
  Alcotest.(check int) "a person who made no Keeper owns none" 0
    (answer |> member "data" |> member "personalKeepers" |> to_list
     |> List.length);
  let without_state = ask worker in
  Alcotest.(check bool)
    "an entry point that supplied no state fails closed" true
    (List.length (without_state |> member "errors" |> to_list) >= 1);
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let service =
    { worker with
      Auth_gate.principal =
        Authz_types.Principal.Service
          (id_or_fail "service_id" (Authz_types.Service_id.of_string "svc-gql-1"))
    }
  in
  List.iter
    (fun (label, caller) ->
      let denied = ask ~authz_state:Authz_state.empty caller in
      Alcotest.(check bool)
        (label ^ " is refused") true
        (List.length (denied |> member "errors" |> to_list) >= 1))
    [ ("a Player", player); ("a service", service) ];
  Alcotest.(check bool) "the field is gated by Owns_keeper" true
    (List.exists
       (fun (p, f, g) ->
         p = "Query" && f = "personalKeepers" && g = Graphql_api.Owns_keeper)
       Graphql_api.field_permissions)

(* Query.providerAccounts reads the accounts of the person the caller is, so
   it needs the authorization state of the request and a membership in it.
   A Player and a service are refused at the gate, and a person the state
   does not know fails with that, not as an empty list. *)
let test_provider_accounts_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let query =
    {|{ providerAccounts { accounts { providerAccountId integrationId kind blocked } runtimes { runtimeId providerAccountId model effort thinking unread } } }|}
  in
  let open Yojson.Safe.Util in
  let ask ?authz_state caller =
    let response =
      Graphql_api.handle_query ~config ~caller ?authz_state ~query ()
    in
    Yojson.Safe.from_string response.body
  in
  let errors answer = answer |> member "errors" |> to_list in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let unknown_person = ask ~authz_state:Authz_state.empty worker in
  Alcotest.(check bool)
    "a person the state has no membership for is an error, not an empty list"
    true
    (List.exists
       (fun e ->
         to_string_option (member "message" e)
         = Some
             (Masc.Provider_accounts_view.error_message
                Masc.Provider_accounts_view.No_membership))
       (errors unknown_person));
  Alcotest.(check bool) "an entry point that supplied no state fails closed" true
    (List.length (errors (ask worker)) >= 1);
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let service =
    { worker with
      Auth_gate.principal =
        Authz_types.Principal.Service
          (id_or_fail "service_id" (Authz_types.Service_id.of_string "svc-gql-1"))
    }
  in
  List.iter
    (fun (label, caller) ->
      let denied = ask ~authz_state:Authz_state.empty caller in
      Alcotest.(check bool)
        (label ^ " is refused") true
        (List.length (errors denied) >= 1))
    [ ("a Player", player); ("a service", service) ];
  Alcotest.(check bool) "the field is gated by Owns_provider" true
    (List.exists
       (fun (p, f, g) ->
         p = "Query" && f = "providerAccounts" && g = Graphql_api.Owns_provider)
       Graphql_api.field_permissions)

let credential_state_name : Runtime_credential_state.t -> string = function
  | Configured -> "CONFIGURED"
  | Not_required -> "NOT_REQUIRED"
  | Client_managed -> "CLIENT_MANAGED"
  | Person_scoped -> "PERSON_SCOPED"
  | Missing -> "MISSING"
  | Unconfigured -> "UNCONFIGURED"

(* Query.runtimeResolved renders the loaded runtime state typed: the same
   runtimes, default route and lanes the view reads, a transport and a
   credential state per runtime, and a standing that names a state. The
   assigned order names its account, so it is called as written, beside the
   order that starts where the service says. *)
let runtime_resolved_toml =
  "[providers.rr_claude]\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.rr_codex]\n\
   protocol = \"codex-app-server\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.assignments]\n\
   assigned = \"codex\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.orders.codex]\n\
   steps = [{ service = \"codex\", model = \"sol\", accounts = [\"rr_codex\"] }]\n\
   \n\
   [runtime.orders.spread]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }, { service = \"codex\", model = \"sol\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.codex]\n\
   start = \"by_keeper\"\n\
   \n\
   [runtime.services.codex.models.sol]\n\
   max-context = 400000\n"

let test_runtime_raw_matches_loaded_config () =
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore saved)
    (fun () ->
      let root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
      mkdir_p root;
      let config_path = Filename.concat root Config_dir_resolver.runtime_toml_filename in
      let source model =
        runtime_resolved_toml
        ^ Printf.sprintf {|
[providers.rr_http]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"
[models.reader]
api-name = %S
max-context = 32000
[rr_http.reader]
|} model
      in
      let original = source "first" in
      write_raw config_path original;
      ok_or_fail "load fixture" (Runtime.init_default ~config_path);
      let open Yojson.Safe.Util in
      let resolved = exec_ok ~config
        {|{ runtimeResolved { runtimes { runtimeId exactBodyDeadlineMissing } } }|}
      in
      let missing =
        resolved |> member "data" |> member "runtimeResolved" |> member "runtimes" |> to_list
        |> List.filter_map (fun row ->
          if row |> member "exactBodyDeadlineMissing" |> to_bool
          then Some (row |> member "runtimeId" |> to_string)
          else None)
      in
      Alcotest.(check (list string)) "only the HTTP slot lacks a body deadline"
        [ "rr_http.reader" ] missing;
      let matches () =
        let raw = exec_ok ~config {|{ runtimeConfigRaw { matchesLoadedConfig } }|} in
        raw |> member "data" |> member "runtimeConfigRaw" |> member "matchesLoadedConfig" |> to_bool
      in
      Alcotest.(check bool) "active source" true (matches ());
      write_raw config_path ("# comment only\n" ^ original);
      Alcotest.(check bool) "same declarations" true (matches ());
      write_raw config_path (source "second");
      Alcotest.(check bool) "same slot with a pending model change" false (matches ());
      write_raw config_path "[runtime\n";
      Alcotest.(check bool) "unreadable source" false (matches ()))

let test_runtime_binding_tables () =
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore saved) @@ fun () ->
  let root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  mkdir_p root;
  let config_path = Filename.concat root Config_dir_resolver.runtime_toml_filename in
  let source = runtime_resolved_toml ^ {|
[models.panel-high]
api-name = "panel"
max-context = 200000
[models.panel-max]
api-name = "panel"
max-context = 200000
|} in
  let shared = source ^ {|
[rr_claude.panel]
efforts = ["high", "max"]
max-concurrent = 3
|} in
  write_raw config_path shared;
  ok_or_fail "load separate models with a shared binding" (Runtime.init_default ~config_path);
  let open Yojson.Safe.Util in
  let rows = exec_ok ~config
    {|{ runtimeResolved { runtimes { runtimeId modelTableId bindingTableKey } } }|}
    |> member "data" |> member "runtimeResolved" |> member "runtimes" |> to_list in
  let row id = List.find (fun r -> member "runtimeId" r |> to_string = id) rows in
  List.iter (fun id ->
    let r = row ("rr_claude." ^ id) in
    Alcotest.(check string) "independent model table" id (member "modelTableId" r |> to_string);
    Alcotest.(check string) "shared binding" "panel" (member "bindingTableKey" r |> to_string))
    ["panel-high"; "panel-max"];
  Alcotest.(check bool) "an order does not own an editable binding" true
    (member "bindingTableKey" (row "rr_codex.sol") = `Null);
  let matches () =
    exec_ok ~config {|{ runtimeConfigRaw { matchesLoadedConfig } }|}
    |> member "data" |> member "runtimeConfigRaw" |> member "matchesLoadedConfig" |> to_bool
  in
  Alcotest.(check bool) "the shared table is current" true (matches ());
  write_raw config_path (source ^ {|
[rr_claude.panel-high]
effort = "high"
max-concurrent = 3
[rr_claude.panel-max]
effort = "max"
max-concurrent = 3
|});
  Alcotest.(check bool) "moving the bindings changes the editing target" false (matches ())

let test_runtime_resolved_review_model_catalog () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore saved) @@ fun () ->
  let config_path = Filename.concat base_path "runtime.toml" in
  write_raw config_path
    {|[runtime]
default = "main"

[providers.agy_rev]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"

[providers.agy_low]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
effort = "low"

[providers.http_missing]
protocol = "messages-http"
kind = "anthropic"
endpoint = "https://api.anthropic.com"
credentials = { type = "env", key = "MASC_TEST_MISSING_REVIEW_KEY_XYZ" }

[runtime.orders.main]
steps = [
  { service = "antigravity", model = "gemini-4-neon-high", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-hydrogen-xhigh", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-argon-high", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-carbon-xhigh", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-other", accounts = ["agy_rev"] },
  { service = "antigravity", model = "default", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-neon", accounts = ["agy_low"] },
  { service = "antigravity", model = "gemini-4-carbon-high", accounts = ["agy_low"] },
]

[runtime.services.antigravity.models.gemini-4-neon-high]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-hydrogen-xhigh]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-argon-high]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-carbon-xhigh]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-other]
max-context = 1048576

[runtime.services.antigravity.models.default]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-neon]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-carbon-high]
max-context = 1048576

[models.opus]
api-name = "claude-opus-5-6"
max-context = 1000000

[http_missing.opus]
|};
  ok_or_fail "load review catalog fixture" (Runtime.init_default ~config_path);
  let open Yojson.Safe.Util in
  let resolved =
    exec_ok ~config
      {|{
          runtimeResolved {
            runtimes {
              runtimeId
              credentialReady
              reviewModel {
                modelIdentity
                displayLabel
                effectiveEffort
                isAntigravity
                status
              }
            }
            reviewModelCatalog {
              families { modelIdentity variantModelIds }
              unspecifiedModels
            }
          }
        }|}
    |> member "data"
    |> member "runtimeResolved"
  in
  let runtimes = resolved |> member "runtimes" |> to_list in
  let row id = List.find (fun r -> member "runtimeId" r |> to_string = id) runtimes in
  let check_rm id ~ready ~identity ~label ~effort ~agy ~status =
    let r = row id in
    Alcotest.(check bool) (id ^ " credentialReady") ready (r |> member "credentialReady" |> to_bool);
    let rm = member "reviewModel" r in
    Alcotest.(check string) (id ^ " modelIdentity") identity (rm |> member "modelIdentity" |> to_string);
    Alcotest.(check string) (id ^ " displayLabel") label (rm |> member "displayLabel" |> to_string);
    Alcotest.(check (option string)) (id ^ " effectiveEffort") effort (rm |> member "effectiveEffort" |> to_string_option);
    Alcotest.(check bool) (id ^ " isAntigravity") agy (rm |> member "isAntigravity" |> to_bool);
    Alcotest.(check string) (id ^ " status") status (rm |> member "status" |> to_string)
  in
  check_rm "agy_rev.gemini-4-neon-high" ~ready:true ~identity:"gemini-4-neon"
    ~label:"gemini-4-neon high" ~effort:(Some "high") ~agy:true ~status:"ELIGIBLE";
  check_rm "agy_rev.gemini-4-hydrogen-xhigh" ~ready:true ~identity:"gemini-4-hydrogen"
    ~label:"gemini-4-hydrogen xhigh" ~effort:(Some "xhigh") ~agy:true ~status:"ELIGIBLE";
  check_rm "agy_rev.gemini-4-argon-high" ~ready:true ~identity:"gemini-4-argon"
    ~label:"gemini-4-argon high" ~effort:(Some "high") ~agy:true ~status:"ELIGIBLE";
  check_rm "agy_rev.gemini-4-carbon-xhigh" ~ready:true ~identity:"gemini-4-carbon"
    ~label:"gemini-4-carbon xhigh" ~effort:(Some "xhigh") ~agy:true ~status:"EFFORT_INVALID";
  check_rm "agy_rev.gemini-4-other" ~ready:true ~identity:"gemini-4-other"
    ~label:"gemini-4-other" ~effort:None ~agy:true ~status:"MODEL_UNSUPPORTED";
  check_rm "agy_rev.default" ~ready:true ~identity:"default"
    ~label:"default" ~effort:None ~agy:true ~status:"MODEL_UNSPECIFIED";
  check_rm "agy_low.gemini-4-neon" ~ready:true ~identity:"gemini-4-neon"
    ~label:"gemini-4-neon low" ~effort:(Some "low") ~agy:true ~status:"ELIGIBLE";
  check_rm "agy_low.gemini-4-carbon-high" ~ready:true ~identity:"gemini-4-carbon"
    ~label:"gemini-4-carbon high" ~effort:(Some "high") ~agy:true ~status:"EFFORT_INVALID";
  check_rm "http_missing.opus" ~ready:false ~identity:"claude-opus-5-6"
    ~label:"claude-opus-5-6" ~effort:None ~agy:false ~status:"ELIGIBLE";
  let catalog = member "reviewModelCatalog" resolved in
  let family_ids =
    catalog |> member "families" |> to_list
    |> List.map (fun f -> member "modelIdentity" f |> to_string)
  in
  List.iter
    (fun expected ->
       Alcotest.(check bool) ("catalog family includes " ^ expected) true
         (List.mem expected family_ids))
    [ "gemini-4-neon"; "gemini-4-carbon"; "gemini-4-hydrogen"; "gemini-4-argon" ];
  let unspecified =
    catalog |> member "unspecifiedModels" |> to_list |> List.map to_string
  in
  Alcotest.(check (list string)) "unspecifiedModels" [ "default"; "auto" ] unspecified

let test_runtime_resolved_query () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_quota_window.reset_for_testing ();
      Option.iter
        (fun scope -> Runtime_credential_refusal.note_answered ~scope)
        (Runtime.quota_scope_of_runtime_id "rr_claude.sonnet");
      Runtime.For_testing.restore saved)
    (fun () ->
      let config_path = Filename.concat base_path "runtime.toml" in
      write_raw config_path runtime_resolved_toml;
      (match Runtime.init_default ~config_path with
       | Ok () -> ()
       | Error detail -> Alcotest.failf "fixture runtime.toml should load: %s" detail);
      let refused_at = Unix.gettimeofday () in
      let resets_at = refused_at +. 3600. in
      (match Runtime.get_runtime_by_id "rr_claude.sonnet" with
       | Some rt ->
           Runtime_candidate_backpressure.note_unstarted_answer
             ~candidate:rt.candidate_backpressure;
           Runtime_credential_refusal.note_refused
             ~scope:(Runtime_instance.quota_scope_of_runtime rt)
             ~at:refused_at Runtime_credential_refusal.Credential_rejected
       | None -> Alcotest.fail "rr_claude.sonnet should be loaded");
      (match Runtime.get_runtime_by_id "rr_codex.sol" with
       | Some rt ->
           Runtime_quota_window.note_exhausted
             ~scope:(Runtime_instance.quota_scope_of_runtime rt)
             ~source:Runtime_quota_window.Provider_quota_refused
             ~resets_at;
           Runtime_candidate_backpressure.note_failed_attempt
             ~candidate:rt.candidate_backpressure
             ~failure:Runtime_candidate_backpressure.Provider_timeout
             ~recorded_by:
               (Runtime_candidate_backpressure.keeper_recorder
                  ~keeper_name:"assigned")
       | None -> Alcotest.fail "rr_codex.sol should be loaded");
      let query =
        {|{
            runtimeResolved {
              generatedAt
              configPath
              defaultRoute
              defaultRuntime { runtimeId }
              runtimes {
                runtimeId
                provider
                providerId
                model
                declaredReasoningEffort
                transport
                exactSlotKind
                exactBodyDeadlineMissing
                isLocal
                credentialState
                credentialReady
                reviewModel {
                  modelIdentity
                  displayLabel
                  effectiveEffort
                  isAntigravity
                  status
                }
                supportsImageInput
                supportsImageOutput
                standing { state cause until { at by } }
                admission { scope declaredMax enforcedForRuntime slots { maxSlots } }
                effectiveMaxContext
                maxContextSource
                maxOutputTokens
                isDefault
                lastAnsweredAt
                accountFactNotedAt
                quotaRest { cause resetStated until }
                failedAttempt { notedAt failure recordedBy }
              }
              lanes { laneId runtimeIds declared order }
              media { visionReader imageGenerator }
              reviewModelCatalog {
                families { modelIdentity variantModelIds }
                unspecifiedModels
              }
              exactLanes {
                __typename
                ... on RuntimeExactLanesRead {
                  lanes { laneId runtimeIds }
                }
                ... on RuntimeExactLanesUnavailable {
                  reason
                }
              }
              assignments {
                keeper
                assignmentSource
                resolved {
                  __typename
                  ... on RuntimeAssignmentLane { laneId }
                  ... on RuntimeAssignmentMissing { missing }
                  ... on RuntimeAssignmentUnavailable {
                    runtimeId
                    message
                    providerId
                    providerLabel
                    modelId
                  }
                }
              }
            }
          }|}
      in
      let open Yojson.Safe.Util in
      let json = exec_ok ~config ~allow_mutations:false query in
      Alcotest.(check bool) "no errors" true (member "errors" json = `Null);
      let resolved = json |> member "data" |> member "runtimeResolved" in
      let view = Masc.Runtime_resolved_view.load ~now:0. ~config in
      Alcotest.(check (option string)) "defaultRoute is the loaded default"
        (Some "main")
        (resolved |> member "defaultRoute" |> to_string_option);
      Alcotest.(check (option string)) "defaultRuntime is the loaded default"
        (Some "rr_claude.sonnet")
        (resolved |> member "defaultRuntime" |> member "runtimeId" |> to_string_option);
      let runtimes = resolved |> member "runtimes" |> to_list in
      Alcotest.(check (list string)) "runtimes are the loaded ones, in order"
        (List.map
           (fun (r : Masc.Runtime_resolved_view.runtime) -> r.runtime_id)
           view.runtimes)
        (List.map (fun r -> r |> member "runtimeId" |> to_string) runtimes);
      Alcotest.(check bool) "the fixture loads two runtimes" true
        (List.length runtimes = 2);
      List.iter
        (fun (r : Masc.Runtime_resolved_view.runtime) ->
          let row =
            List.find
              (fun x -> member "runtimeId" x |> to_string = r.runtime_id)
              runtimes
          in
          Alcotest.(check string) (r.runtime_id ^ " transport") "CLI"
            (row |> member "transport" |> to_string);
          Alcotest.(check string) (r.runtime_id ^ " exactSlotKind: an official client is a CLI slot") "CLI"
            (row |> member "exactSlotKind" |> to_string);
          Alcotest.(check bool) (r.runtime_id ^ " CLI slots need no HTTP deadline")
            false (row |> member "exactBodyDeadlineMissing" |> to_bool);
          Alcotest.(check string) (r.runtime_id ^ " credentialState")
            (credential_state_name r.credential_state)
            (row |> member "credentialState" |> to_string);
          Alcotest.(check bool) (r.runtime_id ^ " credentialReady")
            r.credential_ready
            (row |> member "credentialReady" |> to_bool);
          Alcotest.(check string) (r.runtime_id ^ " reviewModel.modelIdentity")
            r.review_model.model_identity
            (row |> member "reviewModel" |> member "modelIdentity" |> to_string);
          Alcotest.(check bool) (r.runtime_id ^ " has no API admission") true
            (member "admission" row = `Null);
          Alcotest.(check int) (r.runtime_id ^ " effectiveMaxContext")
            r.effective_max_context
            (row |> member "effectiveMaxContext" |> to_int);
          Alcotest.(check string) (r.runtime_id ^ " maxContextSource")
            (Runtime_instance.max_context_source_to_string r.max_context_source)
            (row |> member "maxContextSource" |> to_string);
          Alcotest.(check (option int)) (r.runtime_id ^ " maxOutputTokens")
            r.max_output_tokens
            (row |> member "maxOutputTokens" |> to_int_option);
          Alcotest.(check bool) (r.runtime_id ^ " isDefault")
            r.is_default
            (row |> member "isDefault" |> to_bool);
          Alcotest.(check bool) (r.runtime_id ^ " standing names a state") true
            (List.mem
               (row |> member "standing" |> member "state" |> to_string)
               [ "BLOCKED_ACCOUNT"; "DEFERRED"; "BLOCKED"; "VERIFIED"; "UNVERIFIED" ]))
        view.runtimes;
      let claude_row =
        List.find
          (fun x -> member "runtimeId" x |> to_string = "rr_claude.sonnet")
          runtimes
      in
      Alcotest.(check int) "rr_claude.sonnet effectiveMaxContext" 200_000
        (claude_row |> member "effectiveMaxContext" |> to_int);
      Alcotest.(check bool) "rr_claude.sonnet records lastAnsweredAt" true
        (Option.is_some (claude_row |> member "lastAnsweredAt" |> to_float_option));
      Alcotest.(check (option (float 0.001)))
        "rr_claude.sonnet accountFactNotedAt is when its account refused"
        (Some refused_at)
        (claude_row |> member "accountFactNotedAt" |> to_float_option);
      Alcotest.(check bool) "rr_claude.sonnet has no quotaRest" true
        (member "quotaRest" claude_row = `Null);
      Alcotest.(check bool) "rr_claude.sonnet has no failedAttempt" true
        (member "failedAttempt" claude_row = `Null);
      let codex_row =
        List.find
          (fun x -> member "runtimeId" x |> to_string = "rr_codex.sol")
          runtimes
      in
      Alcotest.(check int) "rr_codex.sol effectiveMaxContext" 400_000
        (codex_row |> member "effectiveMaxContext" |> to_int);
      Alcotest.(check bool) "rr_codex.sol has no lastAnsweredAt" true
        (member "lastAnsweredAt" codex_row = `Null);
      let quota_rest = member "quotaRest" codex_row in
      Alcotest.(check string) "rr_codex.sol quotaRest cause"
        "PROVIDER_QUOTA_REFUSED"
        (quota_rest |> member "cause" |> to_string);
      Alcotest.(check bool) "rr_codex.sol quotaRest resetStated" true
        (quota_rest |> member "resetStated" |> to_bool);
      Alcotest.(check (float 0.001)) "rr_codex.sol quotaRest until" resets_at
        (quota_rest |> member "until" |> to_float);
      let failed_attempt = member "failedAttempt" codex_row in
      Alcotest.(check bool) "rr_codex.sol failedAttempt notedAt is positive"
        true
        (failed_attempt |> member "notedAt" |> to_float > 0.0);
      Alcotest.(check string) "rr_codex.sol failedAttempt failure"
        "PROVIDER_TIMEOUT"
        (failed_attempt |> member "failure" |> to_string);
      Alcotest.(check string) "rr_codex.sol failedAttempt recordedBy"
        "assigned"
        (failed_attempt |> member "recordedBy" |> to_string);
      let exact_typename =
        resolved |> member "exactLanes" |> member "__typename" |> to_string
      in
      Alcotest.(check bool) "exactLanes resolves to union member" true
        (List.mem exact_typename
           [ "RuntimeExactLanesRead"; "RuntimeExactLanesUnavailable" ]);
      let assignments = resolved |> member "assignments" |> to_list in
      let assigned_row =
        List.find
          (fun a -> member "keeper" a |> to_string = "assigned")
          assignments
      in
      Alcotest.(check string) "assigned source is EXPLICIT" "EXPLICIT"
        (assigned_row |> member "assignmentSource" |> to_string);
      let assigned_resolved = member "resolved" assigned_row in
      Alcotest.(check string) "assigned resolves to RuntimeAssignmentLane"
        "RuntimeAssignmentLane"
        (assigned_resolved |> member "__typename" |> to_string);
      Alcotest.(check string) "assigned laneId" "codex"
        (assigned_resolved |> member "laneId" |> to_string);
      let lanes = resolved |> member "lanes" |> to_list in
      Alcotest.(check (list (triple string (list string) bool)))
        "lanes are the declared lanes and the one the assignment resolves to"
        (List.map
           (fun (l : Masc.Runtime_resolved_view.lane) ->
             ( l.lane_id
             , l.runtime_ids
             , (match l.origin with
                | Masc.Runtime_dispatch_lanes.Declared -> true
                | Masc.Runtime_dispatch_lanes.From_assignment -> false) ))
           view.lanes)
        (List.map
           (fun l ->
             ( l |> member "laneId" |> to_string
             , l |> member "runtimeIds" |> to_list |> List.map to_string
             , l |> member "declared" |> to_bool ))
           lanes);
      Alcotest.(check bool) "the assignment's lane is listed" true
        (List.exists
           (fun l -> l |> member "runtimeIds" |> to_list |> List.map to_string = [ "rr_codex.sol" ])
           lanes);
      Alcotest.(check (list (pair string string)))
        "each lane names the order the view walks it in"
        (List.map
           (fun (l : Masc.Runtime_resolved_view.lane) ->
             ( l.lane_id
             , match l.order with
               | Masc.Runtime_resolved_view.Fixed -> "FIXED"
               | Masc.Runtime_resolved_view.Spread_by_keeper -> "SPREAD_BY_KEEPER" ))
           view.lanes)
        (List.map
           (fun l -> (l |> member "laneId" |> to_string, l |> member "order" |> to_string))
           lanes);
      Alcotest.(check (option string)) "the spread lane is spread" (Some "SPREAD_BY_KEEPER")
        (List.find_map
           (fun l ->
             if String.equal (l |> member "laneId" |> to_string) "spread"
             then Some (l |> member "order" |> to_string)
             else None)
           lanes))

(* [is-default] is a key of a binding table, and [isDefault] is what it says. *)
let test_runtime_resolved_is_default () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore saved)
    (fun () ->
      let config_path = Filename.concat base_path "runtime.toml" in
      write_raw config_path
        "[providers.rr_claude]\n\
         protocol = \"claude-code\"\n\
         command = \"/usr/bin/true\"\n\
         \n\
         [models.sonnet]\n\
         api-name = \"sonnet\"\n\
         max-context = 200000\n\
         \n\
         [models.opus]\n\
         api-name = \"opus\"\n\
         max-context = 200000\n\
         \n\
         [rr_claude.sonnet]\n\
         is-default = true\n\
         \n\
         [rr_claude.opus]\n\
         \n\
         [runtime]\n\
         default = \"rr_claude.sonnet\"\n";
      (match Runtime.init_default ~config_path with
       | Ok () -> ()
       | Error detail -> Alcotest.failf "fixture runtime.toml should load: %s" detail);
      let open Yojson.Safe.Util in
      Alcotest.(check (list (pair string bool))) "the marked binding alone is the default"
        [ "rr_claude.opus", false; "rr_claude.sonnet", true ]
        (exec_ok ~config ~allow_mutations:false
           "{ runtimeResolved { runtimes { runtimeId isDefault } } }"
         |> member "data" |> member "runtimeResolved" |> member "runtimes" |> to_list
         |> List.map (fun row ->
              row |> member "runtimeId" |> to_string, row |> member "isDefault" |> to_bool)
         |> List.sort compare))

(* A folder where the database file should be: the read fails, and does not
   answer as a workspace that has no World Memory yet. *)
let test_an_unreadable_world_memory_is_an_error () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  mkdir_p (Masc.World_memory_store.db_path ~base_path);
  let answer =
    exec_ok ~config ~reads_keeper:(fun _ -> true) "{ worldMemory { state } }"
  in
  match answer |> member "errors" with
  | `List [ error ] ->
      Alcotest.(check bool) "the error names the database" true
        (String.starts_with ~prefix:"world memory db unavailable: "
           (error |> member "message" |> to_string))
  | other ->
      Alcotest.failf "expected one error, got %s" (Yojson.Safe.to_string other)

let test_world_memory_query () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let query =
    {|{
        worldMemory {
          state
          indexCount
          digest {
            sha256
            text
            factCount
            digestRevision
            canonicalCount
            wikiCount
            artifactCount
            resourceCount
          }
          claims {
            claimId
            claim
            stage
            facets
            revision
            createdSeq
            updatedSeq
            proposals {
              keeperId
              sourceFactIds
            }
          }
          edges {
            fromFactId
            toFactId
            kind
            reason
            createdSeq
          }
          log {
            __typename
            ... on WorldMemoryLogAvailable {
              lastCommittedSeq
              committedChangesCount
              recent {
                seq
                kind
                factId
                summary
                recordedAt
              }
            }
            ... on WorldMemoryLogUnavailable {
              error
            }
          }
        }
      }|}
  in
  let run_wm () =
    let resp =
      Graphql_api.handle_query ~config
        ~caller:(Masc_test_deps.operator_caller ())
        ~reads_keeper:(fun _ -> true)
        ~allow_mutations:false ~query ()
    in
    (match resp.status with
     | `OK -> ()
     | `Bad_request ->
         Alcotest.failf "worldMemory expected 200 OK, got 400: %s" resp.body);
    let json = Yojson.Safe.from_string resp.body in
    Alcotest.(check bool) "worldMemory no errors" true (member "errors" json = `Null);
    json |> member "data" |> member "worldMemory"
  in
  let missing_wm = run_wm () in
  Alcotest.(check string) "missing state" "MISSING"
    (missing_wm |> member "state" |> to_string);
  Alcotest.(check int) "missing indexCount" 0
    (missing_wm |> member "indexCount" |> to_int);
  Alcotest.(check bool) "missing log is null" true
    (member "log" missing_wm = `Null);
  Alcotest.(check bool) "missing digest is null" true
    (member "digest" missing_wm = `Null);
  let scope_str = "workspace" in
  let scope =
    match Masc.World_memory_types.scope_of_string scope_str with
    | Ok s -> s
    | Error msg -> Alcotest.fail msg
  in
  let unwrap_store label = function
    | Ok v -> v
    | Error err ->
        Alcotest.failf "%s: %s" label
          (Masc.World_memory_store.error_to_string err)
  in
  let claim1 = "Primary port is 8935" in
  let f1 = Masc.World_memory_types.fact_id_of_claim ~scope ~claim:claim1 in
  ignore
    (unwrap_store "upsert f1"
       (Masc.World_memory_store.upsert_fact ~base_path ~now:100.
          ~actor:"wm-fixture-keeper" ~fact_id:f1 ~claim:claim1
          ~category:Masc.Keeper_memory_os_types.Fact
          ~facets:[ "ops"; "runtime" ] ~scope:scope_str
          ~provenance:
            (Masc.World_memory_types.Proposed_by
               { keeper_id = "wm-fixture-keeper"; source_fact_ids = [ "local-secret-1" ] })
          ~lifecycle:Masc.World_memory_types.Canonical));
  let claim2 = "Primary port is 8935 with TLS" in
  let f2 = Masc.World_memory_types.fact_id_of_claim ~scope ~claim:claim2 in
  ignore
    (unwrap_store "upsert f2"
       (Masc.World_memory_store.upsert_fact ~base_path ~now:101.
          ~actor:"helen" ~fact_id:f2 ~claim:claim2
          ~category:Masc.Keeper_memory_os_types.Fact
          ~facets:[ "ops" ] ~scope:scope_str
          ~provenance:
            (Masc.World_memory_types.Proposed_by
               { keeper_id = "helen"; source_fact_ids = [ "local-secret-2" ] })
          ~lifecycle:Masc.World_memory_types.Working));
  ignore
    (unwrap_store "add edge"
       (Masc.World_memory_store.add_edge ~base_path ~now:102.
          ~actor:"helen" ~from_fact_id:f2 ~to_fact_id:f1
          ~kind:Masc.World_memory_types.Refines ~reason:"adds TLS detail"));
  ignore
    (unwrap_store "upsert index"
       (Masc.World_memory_store.upsert_index_entry ~base_path ~now:103.
          ~actor:"wm-fixture-keeper" ~entry_id:"wiki:ops"
          ~kind:Masc.World_memory_types.Wiki_page
          ~title:"Ops Guide" ~uri:"wiki://ops"
          ~summary:"Port configuration" ~facets:[ "ops" ] ~sha256:None));
  ignore
    (unwrap_store "commit digest"
       (Masc.World_memory_store.commit_digest ~base_path ~now:104.
          ~actor:"wm-fixture-keeper" ()));
  let wm = run_wm () in
  Alcotest.(check string) "available state" "AVAILABLE"
    (wm |> member "state" |> to_string);
  Alcotest.(check int) "indexCount reflects indexed wiki entry" 1
    (wm |> member "indexCount" |> to_int);
  let digest = member "digest" wm in
  Alcotest.(check int) "digest factCount" 2 (digest |> member "factCount" |> to_int);
  Alcotest.(check bool) "digestRevision >= 1" true
    (digest |> member "digestRevision" |> to_int >= 1);
  Alcotest.(check int) "digest canonicalCount" 1
    (digest |> member "canonicalCount" |> to_int);
  Alcotest.(check int) "digest wikiCount" 1
    (digest |> member "wikiCount" |> to_int);
  Alcotest.(check int) "digest artifactCount" 0
    (digest |> member "artifactCount" |> to_int);
  Alcotest.(check int) "digest resourceCount" 0
    (digest |> member "resourceCount" |> to_int);
  let claims = wm |> member "claims" |> to_list in
  let c1 =
    List.find (fun c -> member "claimId" c |> to_string = f1) claims
  in
  Alcotest.(check (list string)) "claim facets" [ "ops"; "runtime" ]
    (c1 |> member "facets" |> to_list |> List.map to_string);
  Alcotest.(check int) "claim revision" 1 (c1 |> member "revision" |> to_int);
  let created_seq = c1 |> member "createdSeq" |> to_int in
  let updated_seq = c1 |> member "updatedSeq" |> to_int in
  Alcotest.(check bool) "claim createdSeq > 0" true (created_seq > 0);
  Alcotest.(check bool) "claim updatedSeq >= createdSeq" true
    (updated_seq >= created_seq);
  let proposals =
    c1 |> member "proposals" |> to_list
    |> List.map (fun p ->
         ( p |> member "keeperId" |> to_string
         , p |> member "sourceFactIds" |> to_list |> List.map to_string ))
  in
  Alcotest.(check (list (pair string (list string))))
    "proposals preserve keeperId and scrub Keeper-local sourceFactIds"
    [ ("wm-fixture-keeper", []) ] proposals;
  let edges = wm |> member "edges" |> to_list in
  (match edges with
   | [ edge ] ->
       Alcotest.(check string) "edge kind" "REFINES"
         (edge |> member "kind" |> to_string);
       Alcotest.(check bool) "edge createdSeq > 0" true
         (edge |> member "createdSeq" |> to_int > 0)
   | [] | _ :: _ :: _ -> Alcotest.fail "expected one edge");
  let log = member "log" wm in
  Alcotest.(check string) "log is WorldMemoryLogAvailable"
    "WorldMemoryLogAvailable"
    (log |> member "__typename" |> to_string);
  Alcotest.(check bool) "log lastCommittedSeq > 0" true
    (log |> member "lastCommittedSeq" |> to_int > 0);
  Alcotest.(check bool) "log committedChangesCount > 0" true
    (log |> member "committedChangesCount" |> to_int > 0);
  let recent = log |> member "recent" |> to_list in
  Alcotest.(check bool) "log recent is non-empty" true (recent <> []);
  let valid_kinds =
    [ "FACT_UPSERTED"; "FACT_LIFECYCLE_CHANGED"; "EDGE_ADDED"
    ; "INDEX_UPSERTED"; "DIGEST_COMMITTED" ]
  in
  List.iter
    (fun ev ->
      Alcotest.(check bool) "change seq > 0" true (ev |> member "seq" |> to_int > 0);
      Alcotest.(check bool) "change kind is valid enum" true
        (List.mem (ev |> member "kind" |> to_string) valid_kinds);
      Alcotest.(check bool) "change recordedAt is finite" true
        (Float.is_finite (ev |> member "recordedAt" |> to_float)))
    recent

(* Query.keeperCosts hands the window the server's reader answered over as
   typed fields: a sum no sample reported is null, the three sample counts stay
   apart, a reader that is not supplied fails closed, and a reader's refusal
   is the field's error. *)
let test_keeper_costs_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let counts reported unreported unread : Keeper_cost_view.sample_counts =
    { reported; unreported; unread }
  in
  let row ?total_input_tokens ?total_output_tokens ?cache_read_tokens
      ?cache_creation_tokens ?cache_hit_pct ?p50_latency_ms ?p95_latency_ms
      keeper_name ~total_cost_usd ~total_tokens ~cost_samples ~tokens_samples
      ~sample_count : Keeper_cost_view.keeper_row =
    { keeper_name
    ; total_cost_usd
    ; cost_samples
    ; total_input_tokens
    ; total_output_tokens
    ; total_tokens
    ; cache_read_tokens
    ; cache_creation_tokens
    ; cache_hit_pct
    ; tokens_samples
    ; p50_latency_ms
    ; p95_latency_ms
    ; sample_count
    ; metrics_read = Keeper_cost_view.Read { malformed_rows = 0; unread_turn_rows = 0 }
    }
  in
  let reader ~window_minutes : (Keeper_cost_view.t, string) result =
    Ok
      { Keeper_cost_view.keepers =
          [ row ~total_input_tokens:180 ~total_output_tokens:120
              ~cache_read_tokens:90 ~cache_creation_tokens:15
              ~cache_hit_pct:50.0 ~p50_latency_ms:110.5 ~p95_latency_ms:420.25
              "alpha" ~total_cost_usd:(Some 1.5) ~total_tokens:(Some 300)
              ~cost_samples:(counts 2 1 1) ~tokens_samples:(counts 3 1 0)
              ~sample_count:4
          ; row "beta" ~total_cost_usd:None ~total_tokens:None
              ~cost_samples:(counts 0 2 0) ~tokens_samples:(counts 0 2 0)
              ~sample_count:2
          ]
      ; window_minutes
      ; generated_at = 1790000000.5
      ; reconciliation =
          { keeper_attributed_usd = 1.5
          ; cost_reported_turns = 2
          ; subscription_zero_cost_turns = 3
          ; unread_cost_turns = 1
          ; total_turns = 6
          }
      }
  in
  let query =
    "query Q($w: Int!) { keeperCosts(windowMinutes: $w) { windowMinutes \
     generatedAt keepers { keeperName sampleCount totalTokens totalCostUsd \
     totalInputTokens totalOutputTokens p50LatencyMs p95LatencyMs \
     cacheReadTokens cacheCreationTokens cacheHitPct \
     tokensSamples { reported unreported unread } costSamples { reported \
     unreported unread } } } }"
  in
  let variables_json = `Assoc [ ("w", `Int 60) ] in
  let errors json = json |> member "errors" |> to_list in
  let answered =
    exec_ok ~config ~keeper_costs:reader ~variables_json query
  in
  Alcotest.(check int) "an answered read has no errors" 0
    (match answered |> member "errors" with `Null -> 0 | e -> List.length (to_list e));
  let window = answered |> member "data" |> member "keeperCosts" in
  Alcotest.(check int) "the window is the one asked for" 60
    (window |> member "windowMinutes" |> to_int);
  Alcotest.(check (float 0.0)) "generatedAt is the reader's" 1790000000.5
    (window |> member "generatedAt" |> to_float);
  let by_name name =
    List.find
      (fun r -> r |> member "keeperName" |> to_string = name)
      (window |> member "keepers" |> to_list)
  in
  let counts_of r field =
    let c = r |> member field in
    ( c |> member "reported" |> to_int
    , c |> member "unreported" |> to_int
    , c |> member "unread" |> to_int )
  in
  let triple = Alcotest.(triple int int int) in
  let alpha = by_name "alpha" and beta = by_name "beta" in
  Alcotest.(check (float 0.0)) "a reported cost sum" 1.5
    (alpha |> member "totalCostUsd" |> to_float);
  Alcotest.(check int) "a reported token sum" 300
    (alpha |> member "totalTokens" |> to_int);
  Alcotest.(check int) "a reported input token sum" 180
    (alpha |> member "totalInputTokens" |> to_int);
  Alcotest.(check int) "a reported output token sum" 120
    (alpha |> member "totalOutputTokens" |> to_int);
  Alcotest.(check (float 0.0)) "a reported p50 latency" 110.5
    (alpha |> member "p50LatencyMs" |> to_float);
  Alcotest.(check (float 0.0)) "a reported p95 latency" 420.25
    (alpha |> member "p95LatencyMs" |> to_float);
  Alcotest.(check int) "a reported cache read token sum" 90
    (alpha |> member "cacheReadTokens" |> to_int);
  Alcotest.(check int) "a reported cache creation token sum" 15
    (alpha |> member "cacheCreationTokens" |> to_int);
  Alcotest.(check (float 0.0)) "a reported cache hit pct" 50.0
    (alpha |> member "cacheHitPct" |> to_float);
  Alcotest.(check int) "sample count" 4 (alpha |> member "sampleCount" |> to_int);
  Alcotest.check triple "cost samples keep reported, null and unread apart"
    (2, 1, 1) (counts_of alpha "costSamples");
  Alcotest.check triple "token samples keep reported, null and unread apart"
    (3, 1, 0) (counts_of alpha "tokensSamples");
  Alcotest.(check bool) "a cost no sample reported is null, not 0" true
    (beta |> member "totalCostUsd" = `Null);
  Alcotest.(check bool) "a token sum no sample reported is null, not 0" true
    (beta |> member "totalTokens" = `Null);
  List.iter
    (fun field ->
      Alcotest.(check bool)
        (field ^ " no sample reported is null, not 0")
        true (beta |> member field = `Null))
    [ "totalInputTokens"
    ; "totalOutputTokens"
    ; "p50LatencyMs"
    ; "p95LatencyMs"
    ; "cacheReadTokens"
    ; "cacheCreationTokens"
    ; "cacheHitPct"
    ];
  Alcotest.check triple "a row of nulls counts them as unreported" (0, 2, 0)
    (counts_of beta "costSamples");
  Alcotest.(check bool) "an entry point that supplied no reader fails closed"
    true
    (List.length (errors (exec_ok ~config ~variables_json query)) >= 1);
  let refusal = "window must be a whole number of minutes from 1 to 1440, got 0" in
  let refused =
    exec_ok ~config
      ~keeper_costs:(fun ~window_minutes:_ -> Error refusal)
      ~variables_json:(`Assoc [ ("w", `Int 0) ]) query
  in
  Alcotest.(check bool) "the reader's refusal is the field's error" true
    (List.exists
       (fun e -> to_string_option (member "message" e) = Some refusal)
       (errors refused))

(* Query.keeperGatewaySpend answers a ledger with no rows as an empty window,
   and refuses a window that is not from one day up to the days the ledger
   keeps. The sums themselves are read by [Keeper_efficiency] and tested there. *)
let test_keeper_gateway_spend_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let query =
    "query Q($d: Int!) { keeperGatewaySpend(days: $d) { firstDay lastDay \
     daysWithRows rows { keeperName billingSource requests \
     requestsWithAllowance allowanceUsd } } }"
  in
  let errors json =
    match json |> member "errors" with `Null -> [] | e -> to_list e
  in
  let run days =
    exec_ok ~config ~variables_json:(`Assoc [ ("d", `Int days) ]) query
  in
  let answered = run 1 in
  Alcotest.(check int) "an empty ledger is not an error" 0
    (List.length (errors answered));
  let window = answered |> member "data" |> member "keeperGatewaySpend" in
  Alcotest.(check int) "no day carries a row" 0
    (window |> member "daysWithRows" |> to_int);
  Alcotest.(check int) "no row" 0
    (window |> member "rows" |> to_list |> List.length);
  Alcotest.(check string) "a one-day window starts and ends on one day"
    (window |> member "firstDay" |> to_string)
    (window |> member "lastDay" |> to_string);
  List.iter
    (fun days ->
      Alcotest.(check bool)
        (Printf.sprintf "%d days is refused" days)
        true
        (List.length (errors (run days)) >= 1))
    [ 0; -1; 1_000_000 ]

(* A request's gateway spend reaches the five fields of its row. A swap of
   [requests] and [requestsWithAllowance], or of the label and the Keeper, would
   draw a line that looks right and is wrong. The window is two days so a row
   written just after UTC midnight is still inside it. *)
let test_keeper_gateway_spend_rows_reach_their_fields () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let ts = Unix.gettimeofday () -. 30.0 in
  let tm = Unix.gmtime ts in
  let timestamp =
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
      (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
      tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
  in
  let request_row ~turn gateway =
    Cost_ledger.to_json
      ~extra_fields:(Gateway_spend_fields.to_fields (Some gateway))
      { Cost_ledger.agent = "keeper-gql-gs"
      ; task_id = None
      ; model = "gateway_fixture"
      ; usage =
          Cost_ledger.Usage_reported
            { input_tokens = 10; output_tokens = 5; cost_usd = 0.0 }
      ; usage_projection =
          Cost_ledger.Raw_observation Runtime_usage_scope.Per_request
      ; timestamp
      ; ts_unix = ts
      ; source =
          Cost_ledger.Auto_trajectory
            { trace_id = "trace-gql-gs"
            ; keeper_turn_id = turn
            ; agent_core_turn_ordinal = 0
            }
      }
  in
  let store = Cost_ledger.store_of_base_path ~base_path in
  Fun.protect
    ~finally:(fun () -> Dated_jsonl.close store)
    (fun () ->
      Dated_jsonl.append_at store ~ts
        (request_row ~turn:1
           { Gateway_spend_fields.billing_source = Some "go-plus"
           ; list_cost_usd = Some 0.2
           ; allowance_usd = Some 0.25
           });
      Dated_jsonl.append_at store ~ts
        (request_row ~turn:2
           { Gateway_spend_fields.billing_source = Some "go-plus"
           ; list_cost_usd = Some 0.1
           ; allowance_usd = None
           }));
  let answered =
    exec_ok ~config
      "{ keeperGatewaySpend(days: 2) { daysWithRows rows { keeperName \
       billingSource requests requestsWithAllowance allowanceUsd } } }"
  in
  Alcotest.(check bool) "no errors" true
    (match answered |> member "errors" with `Null -> true | _ -> false);
  let window = answered |> member "data" |> member "keeperGatewaySpend" in
  Alcotest.(check int) "one day carries a row" 1
    (window |> member "daysWithRows" |> to_int);
  match window |> member "rows" |> to_list with
  | [ row ] ->
      Alcotest.(check string) "keeper" "keeper-gql-gs"
        (row |> member "keeperName" |> to_string);
      Alcotest.(check string) "label as the gateway wrote it" "go-plus"
        (row |> member "billingSource" |> to_string);
      Alcotest.(check int) "requests" 2 (row |> member "requests" |> to_int);
      Alcotest.(check int) "requests that carried an allowance" 1
        (row |> member "requestsWithAllowance" |> to_int);
      Alcotest.(check (float 1e-9)) "allowance" 0.25
        (row |> member "allowanceUsd" |> to_float)
  | rows ->
      Alcotest.failf "expected one row, got %d" (List.length rows)

(* Query.runtimeProbe hands the probe the server's loop last found over as
   typed fields: the refresh state, the overall status, each provider's outcome
   and its transport are enum values, a provider that was not asked says
   reachable null, the value's age is null before a probe has landed, and
   [force] reaches the reader as the caller wrote it (inline, as a variable, or
   left out, which is false). A caller without CanReadState, and an entry point
   that supplied no reader, get an error and the reader is never asked. *)
let test_runtime_probe_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let provider runtime_id ~transport ~status ~http_status ~latency_ms ~error :
      Runtime_probe_view.provider =
    { runtime_id
    ; provider_id = "p-" ^ runtime_id
    ; provider_display_name = "Provider"
    ; model_id = "m"
    ; model_api_name = "m-api"
    ; protocol = "openai"
    ; runtime_kind = "http"
    ; transport
    ; auth_kind = "env"
    ; credential_required = true
    ; auth_present = true
    ; status
    ; http_status
    ; latency_ms
    ; model_count = None
    ; content_type = None
    ; downloaded_bytes = None
    ; endpoint_url = None
    ; probe_url = None
    ; error
    ; checked_at = "2026-12-12T00:00:00Z"
    }
  in
  let probe =
    Runtime_probe_view.probe_of_providers
      ~source:"runtime.toml"
      ~checked_at:"2026-12-12T00:00:00Z"
      ~default_runtime_id:(Some "rt-up")
      [ provider "rt-up" ~transport:Runtime_probe_view.Http
          ~status:Runtime_probe_view.Reachable
          ~http_status:(Some 200) ~latency_ms:(Some 12.5) ~error:None
      ; provider "rt-down" ~transport:Runtime_probe_view.Http
          ~status:Runtime_probe_view.Network_error
          ~http_status:None ~latency_ms:(Some 5000.0)
          ~error:(Some "connection refused")
      ; provider "rt-cli" ~transport:Runtime_probe_view.Cli
          ~status:Runtime_probe_view.Skipped_cli
          ~http_status:None ~latency_ms:None ~error:None
      ]
  in
  let asked = ref [] in
  let reader ~force : Runtime_probe_view.envelope =
    asked := force :: !asked;
    { generated_at = "2026-12-12T00:00:01Z"
    ; refreshed_at_unix = Some 1790000000.0
    ; cache_ttl_sec = 30.0
    ; cache_age_sec = (if force then None else Some 12.5)
    ; cache_hit = not force
    ; refresh_state =
        (if force then Runtime_probe_view.Refresh_warming_up
         else Runtime_probe_view.Refresh_fresh)
    ; probe
    }
  in
  let selection =
    "generatedAt cacheTtlSec cacheAgeSec cacheHit refreshState probe { status \
     probeOk summary { runtimes probed reachable failed skipped \
     defaultRuntimeId } providers { runtimeId transport status reachable \
     httpStatus latencyMs error checkedAt } errors observations limitations }"
  in
  let errors json =
    match json |> member "errors" with `Null -> [] | e -> to_list e
  in
  let answered =
    exec_ok ~config ~runtime_probe:reader
      (Printf.sprintf "{ runtimeProbe { %s } }" selection)
  in
  Alcotest.(check int) "an answered read has no errors" 0
    (List.length (errors answered));
  let read = answered |> member "data" |> member "runtimeProbe" in
  let found = read |> member "probe" in
  Alcotest.(check (list bool)) "a read that does not say force is not forced"
    [ false ] !asked;
  Alcotest.(check string) "the refresh state is an enum value" "FRESH"
    (read |> member "refreshState" |> to_string);
  Alcotest.(check (float 0.0)) "the age is the reader's" 12.5
    (read |> member "cacheAgeSec" |> to_float);
  Alcotest.(check bool) "cacheHit is the reader's" true
    (read |> member "cacheHit" |> to_bool);
  Alcotest.(check string) "some failed and one answered is degraded" "DEGRADED"
    (found |> member "status" |> to_string);
  Alcotest.(check bool) "a failure clears probeOk" false
    (found |> member "probeOk" |> to_bool);
  let summary = found |> member "summary" in
  Alcotest.(check (list int)) "the counts the view derived"
    [ 3; 2; 1; 1; 1 ]
    (List.map
       (fun k -> summary |> member k |> to_int)
       [ "runtimes"; "probed"; "reachable"; "failed"; "skipped" ]);
  Alcotest.(check string) "the default runtime" "rt-up"
    (summary |> member "defaultRuntimeId" |> to_string);
  let by_id id =
    List.find
      (fun p -> p |> member "runtimeId" |> to_string = id)
      (found |> member "providers" |> to_list)
  in
  let up = by_id "rt-up" and down = by_id "rt-down" and cli = by_id "rt-cli" in
  Alcotest.(check string) "a provider's outcome is an enum value" "REACHABLE"
    (up |> member "status" |> to_string);
  Alcotest.(check int) "its http status" 200 (up |> member "httpStatus" |> to_int);
  Alcotest.(check string) "a refused connection" "NETWORK_ERROR"
    (down |> member "status" |> to_string);
  Alcotest.(check bool) "a failed provider says reachable false" true
    (down |> member "reachable" = `Bool false);
  Alcotest.(check string) "the error text" "connection refused"
    (down |> member "error" |> to_string);
  Alcotest.(check string) "the transport is an enum value" "CLI"
    (cli |> member "transport" |> to_string);
  Alcotest.(check string) "a provider the probe did not call" "SKIPPED_CLI"
    (cli |> member "status" |> to_string);
  Alcotest.(check bool) "a provider that was not asked says reachable null"
    true
    (cli |> member "reachable" = `Null);
  Alcotest.(check bool) "and has no http status" true
    (cli |> member "httpStatus" = `Null);
  asked := [];
  let forced =
    exec_ok ~config ~runtime_probe:reader
      (Printf.sprintf "{ runtimeProbe(force: true) { %s } }" selection)
  in
  Alcotest.(check (list bool)) "force: true reaches the reader" [ true ] !asked;
  let warming = forced |> member "data" |> member "runtimeProbe" in
  Alcotest.(check string) "the refresh state before a probe landed" "WARMING_UP"
    (warming |> member "refreshState" |> to_string);
  Alcotest.(check bool) "no value yet has no age" true
    (warming |> member "cacheAgeSec" = `Null);
  asked := [];
  let by_variable =
    exec_ok ~config ~runtime_probe:reader
      ~variables_json:(`Assoc [ ("f", `Bool true) ])
      (Printf.sprintf "query Q($f: Boolean) { runtimeProbe(force: $f) { %s } }"
         selection)
  in
  Alcotest.(check int) "a force given as a variable answers" 0
    (List.length (errors by_variable));
  ignore
    (exec_ok ~config ~runtime_probe:reader
       (Printf.sprintf "{ runtimeProbe(force: false) { %s } }" selection));
  Alcotest.(check (list bool)) "a variable and an explicit false reach the reader"
    [ true; false ] (List.rev !asked);
  let messages json =
    List.filter_map (fun e -> to_string_option (member "message" e)) (errors json)
  in
  Alcotest.(check (list string))
    "an entry point that supplied no reader fails closed"
    [ "Runtime probe reader is not configured" ]
    (messages
       (exec_ok ~config (Printf.sprintf "{ runtimeProbe { %s } }" selection)));
  (* A forced read wakes the probe loop, so a caller the gate turns away must
     not reach the reader even when the entry point supplied one. *)
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let ps_id =
    id_or_fail "ps_id" (Authz_types.Permission_set_id.of_string "ps-no-read-state")
  in
  let narrowed =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "tasks-write-only"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      ()
  in
  asked := [];
  List.iter
    (fun (label, caller) ->
      let denied =
        exec_ok ~config ~caller ~runtime_probe:reader
          (Printf.sprintf "{ runtimeProbe(force: true) { %s } }" selection)
      in
      Alcotest.(check bool) (label ^ " is refused") true
        (List.length (errors denied) >= 1);
      Alcotest.(check (list bool)) (label ^ " never reaches the reader") []
        !asked)
    [ ("a player", player); ("a worker narrowed away from CanReadState", narrowed) ]

(* Query.toolSeries hands the chart the buckets, totals, failure classes, and
   top-by-time tools of Tool_metrics_series. The width is an enum, [sinceHours]
   left out is 24, [utcOffsetMin] and [toolName] reach the reader as written
   (inline or as variables, or None when omitted). An entry point that supplied
   no reader, a reader's refusal, an unknown width, and a caller without
   CanReadState each end in an error, and the last two never reach the
   reader. *)
let test_tool_series_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let ok = function
    | Ok v -> v
    | Error e -> Alcotest.failf "series setup: %s" e
  in
  let hour = 3600.0 in
  let until = 1_790_002_800.0 in
  let since = until -. (3.0 *. hour) in
  let series =
    let builder =
      Tool_metrics_series.builder
        (ok
           (Tool_metrics_series.window ~since ~until
              ~width:Tool_metrics_series.Hour ~utc_offset_min:0))
    in
    let sample ?(tool_name = "tool_execute") ?failure_class ts disposition
        duration_ms : Tool_metrics_series.sample =
      { ts
      ; tool_name
      ; disposition
      ; duration_ms
      ; result_bytes = None
      ; failure_class
      ; caller = None
      }
    in
    List.iter
      (fun s -> ok (Tool_metrics_series.add builder s))
      [ sample (since +. 10.0) Tool_metrics_series.Completed 100.0
      ; sample ~failure_class:Tool_result.Runtime_failure (since +. 20.0)
          Tool_metrics_series.Failed 300.0
      ; sample (since +. 30.0) Tool_metrics_series.Completed 200.0
      ; sample ~tool_name:"tool_read" (since +. hour +. 5.0)
          Tool_metrics_series.Deferred 50.0
      ; sample ~tool_name:"tool_read" (since +. hour +. 15.0)
          Tool_metrics_series.Failed 50.0
      ];
    Tool_metrics_series.finish builder
  in
  let asked = ref [] in
  let reader ~since_hours ~width ?utc_offset_min ?tool_name () =
    asked := ((since_hours, width), (utc_offset_min, tool_name)) :: !asked;
    Ok series
  in
  let failure_classes_selection =
    "failureClasses { dependencyUnavailable policyRejection runtimeFailure \
     workflowRejection operatorCancelled }"
  in
  let stat_selection =
    Printf.sprintf
      "callCount failureCount %s failureUnclassifiedCount deferredCount \
       totalMs p50Ms p95Ms maxMs"
      failure_classes_selection
  in
  let selection =
    Printf.sprintf
      "generatedAt windowSince total { %s } topByTime { name usage { %s } } \
       buckets { start callCount failureCount deferredCount p95Ms %s \
       failureUnclassifiedCount totalMs p50Ms maxMs }"
      stat_selection stat_selection failure_classes_selection
  in
  let errors json =
    match json |> member "errors" with `Null -> [] | e -> to_list e
  in
  let messages json =
    List.filter_map (fun e -> to_string_option (member "message" e)) (errors json)
  in
  let width_pp fmt = function
    | Tool_metrics_series.Hour -> Format.pp_print_string fmt "Hour"
    | Tool_metrics_series.Day -> Format.pp_print_string fmt "Day"
  in
  let asked_t =
    Alcotest.(
      list
        (pair
           (pair (float 0.0) (testable width_pp ( = )))
           (pair (option int) (option string))))
  in
  let answered =
    exec_ok ~config ~tool_series:reader
      (Printf.sprintf "{ toolSeries(bucket: HOUR) { %s } }" selection)
  in
  Alcotest.(check int) "an answered read has no errors" 0
    (List.length (errors answered));
  Alcotest.check asked_t "a span left out is 24 hours, offset and tool are None"
    [ ((24.0, Tool_metrics_series.Hour), (None, None)) ] !asked;
  let read = answered |> member "data" |> member "toolSeries" in
  Alcotest.(check (float 0.0)) "generatedAt is the end of the window" until
    (read |> member "generatedAt" |> to_float);
  Alcotest.(check (float 0.0)) "windowSince is the start of the window" since
    (read |> member "windowSince" |> to_float);
  let failure_class_counts obj =
    let fc = obj |> member "failureClasses" in
    List.map
      (fun k -> fc |> member k |> to_int)
      [ "dependencyUnavailable"
      ; "policyRejection"
      ; "runtimeFailure"
      ; "workflowRejection"
      ; "operatorCancelled"
      ]
  in
  let total = read |> member "total" in
  Alcotest.(check (list int)) "total counts" [ 5; 2; 1; 1 ]
    [ total |> member "callCount" |> to_int
    ; total |> member "failureCount" |> to_int
    ; total |> member "failureUnclassifiedCount" |> to_int
    ; total |> member "deferredCount" |> to_int
    ];
  Alcotest.(check (list int)) "total failureClasses" [ 0; 0; 1; 0; 0 ]
    (failure_class_counts total);
  Alcotest.(check (float 0.0)) "total totalMs" 700.0
    (total |> member "totalMs" |> to_float);
  Alcotest.(check (list (option (float 0.0)))) "total percentiles and max"
    [ Some 100.0; Some 300.0; Some 300.0 ]
    (List.map
       (fun k -> to_float_option (total |> member k))
       [ "p50Ms"; "p95Ms"; "maxMs" ]);
  let top = read |> member "topByTime" |> to_list in
  Alcotest.(check (list (pair string (float 0.0))))
    "topByTime ordered by totalMs descending"
    [ ("tool_execute", 600.0); ("tool_read", 100.0) ]
    (List.map
       (fun row ->
         ( row |> member "name" |> to_string
         , row |> member "usage" |> member "totalMs" |> to_float ))
       top);
  let buckets = read |> member "buckets" |> to_list in
  Alcotest.(check (list (float 0.0))) "one bucket per hour, oldest first"
    [ since; since +. hour; since +. (2.0 *. hour) ]
    (List.map (fun b -> b |> member "start" |> to_float) buckets);
  let counts b =
    List.map
      (fun k -> b |> member k |> to_int)
      [ "callCount"; "failureCount"; "deferredCount"; "failureUnclassifiedCount" ]
  in
  Alcotest.(check (list (list int))) "the counts of each bucket"
    [ [ 3; 1; 0; 0 ]; [ 2; 1; 1; 1 ]; [ 0; 0; 0; 0 ] ]
    (List.map counts buckets);
  Alcotest.(check (list (list int))) "per-bucket failureClasses"
    [ [ 0; 0; 1; 0; 0 ]; [ 0; 0; 0; 0; 0 ]; [ 0; 0; 0; 0; 0 ] ]
    (List.map failure_class_counts buckets);
  Alcotest.(check (list (float 0.0))) "per-bucket totalMs"
    [ 600.0; 100.0; 0.0 ]
    (List.map (fun b -> b |> member "totalMs" |> to_float) buckets);
  (* The three durations 100, 200 and 300 ms give a p50 of 200 and a p95 of
     300, so a field read from the wrong percentile shows. *)
  Alcotest.(check (list (option (float 0.0)))) "a bucket where nothing ran has no p50"
    [ Some 200.0; Some 50.0; None ]
    (List.map (fun b -> to_float_option (b |> member "p50Ms")) buckets);
  Alcotest.(check (list (option (float 0.0)))) "a bucket where nothing ran has no p95"
    [ Some 300.0; Some 50.0; None ]
    (List.map (fun b -> to_float_option (b |> member "p95Ms")) buckets);
  Alcotest.(check (list (option (float 0.0)))) "a bucket where nothing ran has no max"
    [ Some 300.0; Some 50.0; None ]
    (List.map (fun b -> to_float_option (b |> member "maxMs")) buckets);
  asked := [];
  ignore
    (exec_ok ~config ~tool_series:reader
       "{ toolSeries(bucket: DAY, sinceHours: 48, utcOffsetMin: 540, toolName: \
        \"Execute\") { generatedAt } }");
  Alcotest.check asked_t "inline span, width, offset and tool reach the reader"
    [ ((48.0, Tool_metrics_series.Day), (Some 540, Some "Execute")) ] !asked;
  asked := [];
  let by_variable =
    exec_ok ~config ~tool_series:reader
      ~variables_json:
        (`Assoc
          [ ("b", `String "DAY")
          ; ("h", `Int 6)
          ; ("o", `Int (-300))
          ; ("t", `String "tool_execute")
          ])
      "query Q($b: ToolSeriesWidth!, $h: Int, $o: Int, $t: String) { \
       toolSeries(bucket: $b, sinceHours: $h, utcOffsetMin: $o, toolName: $t) \
       { generatedAt } }"
  in
  Alcotest.(check int) "variables answer" 0 (List.length (errors by_variable));
  Alcotest.check asked_t "variables reach the reader"
    [ ((6.0, Tool_metrics_series.Day), (Some (-300), Some "tool_execute")) ]
    !asked;
  Alcotest.(check (list string))
    "an entry point that supplied no reader fails closed"
    [ "Tool series reader is not configured" ]
    (messages
       (exec_ok ~config "{ toolSeries(bucket: HOUR) { generatedAt } }"));
  let refusal = "window is longer than 31 days" in
  Alcotest.(check (list string)) "the reader's refusal is the field's error"
    [ refusal ]
    (messages
       (exec_ok ~config
          ~tool_series:(fun ~since_hours:_ ~width:_ ?utc_offset_min:_ ?tool_name:_ () ->
            Error refusal)
          "{ toolSeries(bucket: HOUR, sinceHours: 99999) { generatedAt } }"));
  (* The width is an enum, so a value outside it is refused before or during
     execution, whichever stage the schema checks enum literals at. *)
  asked := [];
  let unknown_width =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ()) ~tool_series:reader
      ~query:"{ toolSeries(bucket: WEEK) { generatedAt } }" ()
  in
  Alcotest.(check bool) "a width that is not an enum value is refused" true
    (match unknown_width.status with
     | `Bad_request -> true
     | `OK ->
         List.length (errors (Yojson.Safe.from_string unknown_width.body)) >= 1);
  Alcotest.check asked_t "and never reaches the reader" [] !asked;
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let ps_id =
    id_or_fail "ps_id" (Authz_types.Permission_set_id.of_string "ps-no-read-state")
  in
  let narrowed =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "tasks-write-only"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      ()
  in
  asked := [];
  List.iter
    (fun (label, caller) ->
      let denied =
        exec_ok ~config ~caller ~tool_series:reader
          "{ toolSeries(bucket: HOUR) { generatedAt } }"
      in
      Alcotest.(check bool) (label ^ " is refused") true
        (List.length (errors denied) >= 1);
      Alcotest.check asked_t (label ^ " never reaches the reader") [] !asked)
    [ ("a player", player); ("a worker narrowed away from CanReadState", narrowed) ]

(* Query.runtimeMetrics exposes bucketMinutes, attributedReadings and per-runtime
   readingCount from Runtime_metrics_history and Model_inference_metrics. *)
let test_runtime_metrics_query () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let now = Unix.gettimeofday () in
  let ts = now -. 30.0 in
  let tm = Unix.gmtime ts in
  let timestamp =
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
      (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
      tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
  in
  let reading_row ~lane_attempt_index ~runtime_id ~reading_index =
    Cost_ledger.to_json
      { Cost_ledger.agent = "keeper"
      ; task_id = None
      ; model = "runtime_lane_fixture"
      ; usage =
          Cost_ledger.Usage_reported
            { input_tokens = 200; output_tokens = 20; cost_usd = 0.0 }
      ; usage_projection =
          Cost_ledger.Resolved_attempt_delta
            { routing_run_id = "run-gql-rm"
            ; lane_attempt_index
            ; runtime_id
            ; reading_index
            }
      ; timestamp
      ; ts_unix = ts
      ; source =
          Cost_ledger.Auto_trajectory
            { trace_id = "trace-gql-rm"
            ; keeper_turn_id = 1
            ; agent_core_turn_ordinal = reading_index
            }
      }
  in
  let store = Cost_ledger.store_of_base_path ~base_path in
  Fun.protect
    ~finally:(fun () -> Dated_jsonl.close store)
    (fun () ->
      Dated_jsonl.append_at store ~ts
        (reading_row ~lane_attempt_index:0 ~runtime_id:"lane.alpha"
           ~reading_index:0);
      Dated_jsonl.append_at store ~ts
        (reading_row ~lane_attempt_index:0 ~runtime_id:"lane.alpha"
           ~reading_index:1);
      Dated_jsonl.append_at store ~ts
        (reading_row ~lane_attempt_index:1 ~runtime_id:"lane.beta"
           ~reading_index:0));
  let query =
    "{ runtimeMetrics { __typename ... on RuntimeMetricsReady { windowMinutes \
     bucketMinutes attributedEntries attributedReadings unattributedEntries \
     runtimes { runtimeId entryCount readingCount } } } }"
  in
  let answered = exec_ok ~config query in
  Alcotest.(check int) "runtimeMetrics has no errors" 0
    (match answered |> member "errors" with
     | `Null -> 0
     | e -> List.length (to_list e));
  let rm = answered |> member "data" |> member "runtimeMetrics" in
  Alcotest.(check string) "observation is ready" "RuntimeMetricsReady"
    (rm |> member "__typename" |> to_string);
  Alcotest.(check int) "windowMinutes matches Runtime_metrics_history"
    Masc.Runtime_metrics_history.window_minutes
    (rm |> member "windowMinutes" |> to_int);
  Alcotest.(check int) "bucketMinutes matches Runtime_metrics_history"
    Masc.Runtime_metrics_history.bucket_minutes
    (rm |> member "bucketMinutes" |> to_int);
  Alcotest.(check int) "attributedEntries" 0
    (rm |> member "attributedEntries" |> to_int);
  Alcotest.(check int) "attributedReadings" 3
    (rm |> member "attributedReadings" |> to_int);
  let runtimes = rm |> member "runtimes" |> to_list in
  let reading_count_of id =
    runtimes
    |> List.find (fun r -> r |> member "runtimeId" |> to_string = id)
    |> member "readingCount" |> to_int
  in
  Alcotest.(check int) "lane.alpha readingCount" 2
    (reading_count_of "lane.alpha");
  Alcotest.(check int) "lane.beta readingCount" 1
    (reading_count_of "lane.beta")

(* Query.modelsMetrics hands the Models view the aggregate of
   Model_inference_metrics: the window, the bucket width and the entry totals,
   and per model the row the view draws with its buckets. A model is named by
   its public runtime-lane label, never by the model key. [bucketMinutes] left
   out is 0, and both arguments reach the reader as the caller wrote them
   (inline or as variables). An entry point that supplied no reader, a reader's
   refusal, an argument left out, and a caller without CanReadState each end in
   an error, and the last two never reach the reader. *)
let test_models_metrics_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let module M = Model_inference_metrics in
  let raw_model = "openrouter:secret-model" in
  let zero_stats model_id : M.model_stats =
    { model_id
    ; entry_count = 0
    ; avg_tok_per_sec = None
    ; p50_tok_per_sec = None
    ; p95_tok_per_sec = None
    ; prompt_avg_tok_per_sec = None
    ; prompt_p50_tok_per_sec = None
    ; prompt_p95_tok_per_sec = None
    ; hw_decode_avg_tok_per_sec = None
    ; hw_decode_p50_tok_per_sec = None
    ; hw_decode_p95_tok_per_sec = None
    ; max_peak_memory_gb = None
    ; thinking_fraction = None
    ; avg_latency_ms = None
    ; p50_latency_ms = None
    ; p95_latency_ms = None
    ; total_input_tokens = None
    ; total_output_tokens = None
    ; total_cache_read_tokens = None
    ; cached_input = None
    ; total_cache_creation_tokens = None
    ; total_reasoning_tokens = None
    ; usage_sample_count = 0
    ; telemetry_sample_count = 0
    ; usage_missing_count = 0
    ; telemetry_missing_count = 0
    ; coverage_status = M.Coverage_full
    ; primary_coverage_stage = None
    ; primary_coverage_reason = None
    ; coverage_reason_counts = []
    ; success_count = 0
    ; error_count = 0
    ; total_cost_usd = None
    ; avg_tool_calls_per_turn = 0.0
    ; total_tool_calls = 0
    ; top_tools = []
    ; recent_entries = []
    ; buckets = []
    }
  in
  (* Every number differs from its neighbours, so a field read from the wrong
     column shows. *)
  let busy : M.model_stats =
    { (zero_stats raw_model) with
      entry_count = 4
    ; success_count = 3
    ; error_count = 1
    ; avg_tok_per_sec = Some 42.5
    ; p50_latency_ms = Some 110.0
    ; p95_latency_ms = Some 330.0
    ; total_input_tokens = Some 1000
    ; total_output_tokens = Some 200
    ; total_cache_read_tokens = Some 500
    ; total_cache_creation_tokens = Some 50
    ; cached_input =
        Some { ci_input_tokens = 800; ci_cache_read_tokens = 500; ci_sample_count = 3 }
    ; total_cost_usd = Some 1.25
    ; total_tool_calls = 7
    ; buckets =
        [ { b_ts_start = 1_790_000_000.0
          ; b_entry_count = 4
          ; b_success_count = 3
          ; b_error_count = 1
          ; b_p50_latency_ms = Some 105.0
          ; b_p95_latency_ms = Some 320.0
          ; b_error_rate = 0.25
          ; b_total_cost_usd = Some 1.5
          ; b_cache_hit_ratio = Some 0.625
          ; b_cached_input =
              Some { ci_input_tokens = 400; ci_cache_read_tokens = 250; ci_sample_count = 2 }
          ; b_input_tokens = Some 900
          ; b_output_tokens = Some 190
          ; b_cache_read_tokens = Some 450
          }
        ]
    }
  in
  let idle : M.model_stats = zero_stats "local:idle" in
  let aggregate : M.aggregate =
    { window_minutes = 60
    ; bucket_minutes = 30
    ; models = [ busy; idle ]
    ; total_entries = 4
    ; total_error_entries = 1
    ; latency_buckets = []
    ; cost_read =
        Ok { malformed_rows = 0; schema_violation_rows = 0; identity_conflict_rows = 0 }
    }
  in
  let asked = ref [] in
  let reader ~window_minutes ~bucket_minutes =
    asked := (window_minutes, bucket_minutes) :: !asked;
    Ok aggregate
  in
  let selection =
    "windowMinutes bucketMinutes totalEntries totalErrorEntries models { \
     modelId entryCount successCount errorCount avgTokPerSec p50LatencyMs \
     p95LatencyMs totalInputTokens totalOutputTokens totalCacheReadTokens \
     totalCacheCreationTokens cachedInput { inputTokens cacheReadTokens \
     sampleCount } totalCostUsd totalToolCalls buckets { tsStart entryCount \
     successCount errorCount p50LatencyMs p95LatencyMs errorRate totalCostUsd \
     cacheHitRatio cachedInput { inputTokens cacheReadTokens sampleCount } \
     inputTokens outputTokens cacheReadTokens } }"
  in
  let errors json =
    match json |> member "errors" with `Null -> [] | e -> to_list e
  in
  let messages json =
    List.filter_map (fun e -> to_string_option (member "message" e)) (errors json)
  in
  let asked_t = Alcotest.(list (pair int int)) in
  let answered =
    exec_ok ~config ~models_metrics:reader
      (Printf.sprintf
         "{ modelsMetrics(windowMinutes: 60, bucketMinutes: 30) { %s } }"
         selection)
  in
  Alcotest.(check int) "an answered read has no errors" 0
    (List.length (errors answered));
  Alcotest.check asked_t "both arguments reach the reader" [ (60, 30) ] !asked;
  let read = answered |> member "data" |> member "modelsMetrics" in
  Alcotest.(check (list int)) "the window, bucket and entry totals"
    [ 60; 30; 4; 1 ]
    (List.map
       (fun k -> read |> member k |> to_int)
       [ "windowMinutes"; "bucketMinutes"; "totalEntries"; "totalErrorEntries" ]);
  let models = read |> member "models" |> to_list in
  Alcotest.(check int) "one row per model" 2 (List.length models);
  let row = List.hd models and quiet = List.nth models 1 in
  (* The label is a digest of the key, so the same key keeps its label and the
     key itself is never emitted. *)
  let expected_label =
    "runtime_lane_" ^ String.sub (Digest.to_hex (Digest.string raw_model)) 0 12
  in
  Alcotest.(check string) "a model is named by its public lane label"
    expected_label
    (row |> member "modelId" |> to_string);
  let body = Yojson.Safe.to_string answered in
  let mentions needle =
    let n = String.length needle and h = String.length body in
    let rec at i = i + n <= h && (String.sub body i n = needle || at (i + 1)) in
    at 0
  in
  Alcotest.(check bool) "the model key is not in the answer" false
    (mentions "secret-model" || mentions "openrouter");
  let ints r keys = List.map (fun k -> r |> member k |> to_int) keys in
  Alcotest.(check (list int)) "the row's counts"
    [ 4; 3; 1; 7 ]
    (ints row [ "entryCount"; "successCount"; "errorCount"; "totalToolCalls" ]);
  Alcotest.(check (list (option int))) "the row's token totals"
    [ Some 1000; Some 200; Some 500; Some 50 ]
    (List.map
       (fun k -> to_int_option (row |> member k))
       [ "totalInputTokens"; "totalOutputTokens"; "totalCacheReadTokens"
       ; "totalCacheCreationTokens" ]);
  Alcotest.(check (list (option (float 0.0)))) "the row's rates, latencies and cost"
    [ Some 42.5; Some 110.0; Some 330.0; Some 1.25 ]
    (List.map
       (fun k -> to_float_option (row |> member k))
       [ "avgTokPerSec"; "p50LatencyMs"; "p95LatencyMs"; "totalCostUsd" ]);
  Alcotest.(check (list int)) "the row's cached-input pair" [ 800; 500; 3 ]
    (ints (row |> member "cachedInput")
       [ "inputTokens"; "cacheReadTokens"; "sampleCount" ]);
  let bucket = row |> member "buckets" |> to_list |> List.hd in
  Alcotest.(check (float 0.0)) "the bucket's start" 1_790_000_000.0
    (bucket |> member "tsStart" |> to_float);
  Alcotest.(check (list int)) "the bucket's counts" [ 4; 3; 1 ]
    (ints bucket [ "entryCount"; "successCount"; "errorCount" ]);
  Alcotest.(check (list (option (float 0.0)))) "the bucket's latencies, rate, cost and ratio"
    [ Some 105.0; Some 320.0; Some 0.25; Some 1.5; Some 0.625 ]
    (List.map
       (fun k -> to_float_option (bucket |> member k))
       [ "p50LatencyMs"; "p95LatencyMs"; "errorRate"; "totalCostUsd"
       ; "cacheHitRatio" ]);
  Alcotest.(check (list (option int))) "the bucket's token totals"
    [ Some 900; Some 190; Some 450 ]
    (List.map
       (fun k -> to_int_option (bucket |> member k))
       [ "inputTokens"; "outputTokens"; "cacheReadTokens" ]);
  Alcotest.(check (list int)) "the bucket's cached-input pair" [ 400; 250; 2 ]
    (ints (bucket |> member "cachedInput")
       [ "inputTokens"; "cacheReadTokens"; "sampleCount" ]);
  Alcotest.(check bool) "a model with nothing reported has null fields, not zeros"
    true
    (List.for_all
       (fun k -> member k quiet = `Null)
       [ "avgTokPerSec"; "p50LatencyMs"; "p95LatencyMs"; "totalInputTokens"
       ; "totalOutputTokens"; "totalCacheReadTokens"
       ; "totalCacheCreationTokens"; "cachedInput"; "totalCostUsd" ]);
  Alcotest.(check int) "and no buckets" 0
    (List.length (quiet |> member "buckets" |> to_list));
  asked := [];
  ignore
    (exec_ok ~config ~models_metrics:reader
       "{ modelsMetrics(windowMinutes: 1440) { windowMinutes } }");
  Alcotest.check asked_t "a bucket width left out is 0" [ (1440, 0) ] !asked;
  asked := [];
  let by_variable =
    exec_ok ~config ~models_metrics:reader
      ~variables_json:(`Assoc [ ("w", `Int 30); ("b", `Int 5) ])
      "query Q($w: Int!, $b: Int) { modelsMetrics(windowMinutes: $w, \
       bucketMinutes: $b) { windowMinutes } }"
  in
  Alcotest.(check int) "variables answer" 0 (List.length (errors by_variable));
  Alcotest.check asked_t "variables reach the reader" [ (30, 5) ] !asked;
  Alcotest.(check (list string))
    "an entry point that supplied no reader fails closed"
    [ "Models metrics reader is not configured" ]
    (messages
       (exec_ok ~config "{ modelsMetrics(windowMinutes: 60) { windowMinutes } }"));
  let refusal = "window must be between 1 and 10080 minutes" in
  Alcotest.(check (list string)) "the reader's refusal is the field's error"
    [ refusal ]
    (messages
       (exec_ok ~config
          ~models_metrics:(fun ~window_minutes:_ ~bucket_minutes:_ -> Error refusal)
          "{ modelsMetrics(windowMinutes: 99999) { windowMinutes } }"));
  asked := [];
  let no_window =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ()) ~models_metrics:reader
      ~query:"{ modelsMetrics { windowMinutes } }" ()
  in
  Alcotest.(check bool) "a window left out is refused" true
    (match no_window.status with
     | `Bad_request -> true
     | `OK ->
         List.length (errors (Yojson.Safe.from_string no_window.body)) >= 1);
  Alcotest.check asked_t "and never reaches the reader" [] !asked;
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let ps_id =
    id_or_fail "ps_id" (Authz_types.Permission_set_id.of_string "ps-no-read-state")
  in
  let narrowed =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "tasks-write-only"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      ()
  in
  asked := [];
  List.iter
    (fun (label, caller) ->
      let denied =
        exec_ok ~config ~caller ~models_metrics:reader
          "{ modelsMetrics(windowMinutes: 60) { windowMinutes } }"
      in
      Alcotest.(check bool) (label ^ " is refused") true
        (List.length (errors denied) >= 1);
      Alcotest.check asked_t (label ^ " never reaches the reader") [] !asked)
    [ ("a player", player); ("a worker narrowed away from CanReadState", narrowed) ]

(* Query.runtimeAccounts renders the operator's accounts typed: the accounts
   and their order are the view's, an account that reported carries its
   windows with the kind, utilization, source and role as variants, and one
   that has not says since when it has been silent. The usage table is
   process-wide and has no reset; the provider ids here are this test's own. *)
let runtime_accounts_toml =
  "[providers.ra_claude]\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.ra_codex]\n\
   protocol = \"codex-app-server\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.orders.codex]\n\
   steps = [{ service = \"codex\", model = \"sol\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.codex.models.sol]\n\
   max-context = 400000\n"

let test_runtime_accounts_query () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore saved)
    (fun () ->
      let module U = Runtime_provider_usage_window in
      let config_path = Filename.concat base_path "runtime.toml" in
      write_raw config_path runtime_accounts_toml;
      (match Runtime.init_default ~config_path with
       | Ok () -> ()
       | Error detail -> Alcotest.failf "fixture runtime.toml should load: %s" detail);
      let claude_scope =
        match Runtime.quota_scope_of_runtime_id "ra_claude.sonnet" with
        | Some scope -> scope
        | None -> Alcotest.fail "ra_claude.sonnet has no quota scope"
      in
      let ninety_minutes =
        match U.Positive_minutes.of_int 90 with
        | Some minutes -> minutes
        | None -> Alcotest.fail "90 is a positive number of minutes"
      in
      U.record ~scope:claude_scope ~observed_at:1790180000.0
        { U.source = U.Claude_code_rate_limit_event
        ; windows =
            [ { U.limit_id = None
              ; model_group = None
              ; kind = U.Five_hour
              ; role = U.Gates_model_calls
              ; utilization = U.Fraction 0.67
              ; resets_at = Some 1790187000
              }
            ; { U.limit_id = Some "extra"
              ; model_group = None
              ; kind = U.Duration_minutes ninety_minutes
              ; role = U.Counts_other_use
              ; utilization = U.Credit_unlimited
              ; resets_at = None
              }
            ]
        };
      let query =
        {|{
            runtimeAccounts {
              label
              scopeId
              runtimeIds
              credentialState
              providers { providerId displayName }
              credentialSource {
                __typename
                ... on RuntimeAccountCredentialEnv { name }
                ... on RuntimeAccountCredentialFile { path }
                ... on RuntimeAccountCredentialOfficialClientHome { client home }
                ... on RuntimeAccountCredentialProviderRow { provider }
              }
              usage {
                __typename
                ... on RuntimeAccountUsageNotReported { since }
                ... on RuntimeAccountUsageReportedNoWindows { source observedAt }
                ... on RuntimeAccountUsageReported {
                  windows {
                    limitId
                    resetsAt
                    observedAt
                    source
                    role
                    window {
                      __typename
                      ... on UsageWindowKindNamed { name }
                      ... on UsageWindowKindMinutes { minutes }
                      ... on UsageWindowKindLabel { label }
                    }
                    utilization {
                      __typename
                      ... on UsageUtilizationFraction { fraction }
                      ... on UsageUtilizationPercent { percent }
                      ... on UsageUtilizationUsd { used limit }
                      ... on UsageUtilizationCreditBalance { currency total remaining }
                      ... on UsageUtilizationCreditOverage { inUse }
                      ... on UsageUtilizationCreditMark { mark }
                    }
                  }
                }
              }
              standing { state }
            }
          }|}
      in
      let open Yojson.Safe.Util in
      let json = exec_ok ~config ~allow_mutations:false query in
      Alcotest.(check bool) "no errors" true (member "errors" json = `Null);
      let accounts = json |> member "data" |> member "runtimeAccounts" |> to_list in
      let view = Masc.Runtime_accounts_view.load ~now:0. in
      Alcotest.(check (list string)) "accounts are the view's, in its order"
        (List.map
           (fun (a : Masc.Runtime_accounts_view.account) -> a.label)
           view.accounts)
        (List.map (fun a -> a |> member "label" |> to_string) accounts);
      let row_of runtime_id =
        match
          List.find_opt
            (fun a ->
              a |> member "runtimeIds" |> to_list |> List.map to_string
              = [ runtime_id ])
            accounts
        with
        | Some row -> row
        | None -> Alcotest.failf "no account lists only %s" runtime_id
      in
      let claude = row_of "ra_claude.sonnet" in
      let codex = row_of "ra_codex.sol" in
      List.iter
        (fun (a : Masc.Runtime_accounts_view.account) ->
          let row =
            List.find (fun r -> member "label" r |> to_string = a.label) accounts
          in
          Alcotest.(check string) (a.label ^ " scopeId") a.scope_id
            (row |> member "scopeId" |> to_string);
          Alcotest.(check string) (a.label ^ " credentialState")
            (credential_state_name a.credential_state)
            (row |> member "credentialState" |> to_string);
          Alcotest.(check bool) (a.label ^ " standing names a state") true
            (List.mem
               (row |> member "standing" |> member "state" |> to_string)
               [ "BLOCKED_ACCOUNT"; "DEFERRED"; "BLOCKED"; "VERIFIED"; "UNVERIFIED" ]))
        view.accounts;
      Alcotest.(check (list string)) "the Claude account names its provider"
        [ "ra_claude" ]
        (claude |> member "providers" |> to_list
         |> List.map (fun p -> p |> member "providerId" |> to_string));
      Alcotest.(check string) "an account that has not reported says since when"
        "RuntimeAccountUsageNotReported"
        (codex |> member "usage" |> member "__typename" |> to_string);
      Alcotest.(check (float 1e-6)) "since is the start of this process's table"
        U.recording_since
        (codex |> member "usage" |> member "since" |> to_float);
      let usage = claude |> member "usage" in
      Alcotest.(check string) "an account that reported lists its windows"
        "RuntimeAccountUsageReported"
        (usage |> member "__typename" |> to_string);
      let windows = usage |> member "windows" |> to_list in
      Alcotest.(check int) "both reported windows are listed" 2 (List.length windows);
      let window_of kind =
        match
          List.find_opt
            (fun w -> w |> member "window" |> member "__typename" |> to_string = kind)
            windows
        with
        | Some w -> w
        | None -> Alcotest.failf "no window of kind %s" kind
      in
      let five_hour = window_of "UsageWindowKindNamed" in
      Alcotest.(check string) "a named window says which"
        "FIVE_HOUR"
        (five_hour |> member "window" |> member "name" |> to_string);
      Alcotest.(check string) "a fraction is a fraction"
        "UsageUtilizationFraction"
        (five_hour |> member "utilization" |> member "__typename" |> to_string);
      Alcotest.(check (float 1e-9)) "the fraction is as reported" 0.67
        (five_hour |> member "utilization" |> member "fraction" |> to_float);
      Alcotest.(check (float 1e-6)) "resetsAt is as reported" 1790187000.0
        (five_hour |> member "resetsAt" |> to_float);
      Alcotest.(check string) "source" "CLAUDE_CODE_RATE_LIMIT_EVENT"
        (five_hour |> member "source" |> to_string);
      Alcotest.(check string) "role" "GATES_MODEL_CALLS"
        (five_hour |> member "role" |> to_string);
      Alcotest.(check bool) "no limit id on the first window" true
        (member "limitId" five_hour = `Null);
      let ninety = window_of "UsageWindowKindMinutes" in
      Alcotest.(check int) "a window of stated length says its minutes" 90
        (ninety |> member "window" |> member "minutes" |> to_int);
      Alcotest.(check string) "an unlimited credit is a mark, not a number"
        "UsageUtilizationCreditMark"
        (ninety |> member "utilization" |> member "__typename" |> to_string);
      Alcotest.(check string) "the mark says unlimited" "UNLIMITED"
        (ninety |> member "utilization" |> member "mark" |> to_string);
      Alcotest.(check (option string)) "the limit id is as reported" (Some "extra")
        (ninety |> member "limitId" |> to_string_option);
      Alcotest.(check bool) "a window with no reset says none" true
        (member "resetsAt" ninety = `Null);
      Alcotest.(check bool) "the field is gated by CanAdmin" true
        (List.exists
           (fun (p, f, g) ->
             p = "Query" && f = "runtimeAccounts"
             && g = Graphql_api.Holds Masc_domain.CanAdmin)
           Graphql_api.field_permissions))

(* 17a. Query.skills answers with one of the two catalog members. Which one
       depends on whether this process has published a snapshot for the
       workspace, so the test selects both and checks the answer is a member. *)
let test_skills_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let query =
    {|{
        skills {
          __typename
          ... on SkillCatalogUnready { state }
          ... on SkillCatalogReady {
            snapshotRevision
            surfaces { __typename }
            shadows { winner { name } shadowed { name } }
            rejections { sourceId packageId kind }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let json = exec_ok ~config ~allow_mutations:false query in
  Alcotest.(check bool) "no errors" true (member "errors" json = `Null);
  let typename =
    json |> member "data" |> member "skills" |> member "__typename" |> to_string
  in
  Alcotest.(check bool) "a catalog member" true
    (List.mem typename [ "SkillCatalogReady"; "SkillCatalogUnready" ])

(* A Skill whose SKILL.md the catalog refused is listed with the sentence that
   says what to fix. *)
let test_a_rejected_skill_says_why () =
  with_workspace @@ fun ~base_path ~config ->
  let folder = Filename.concat base_path "skills/directory-name" in
  mkdir_p folder;
  write_raw (Filename.concat folder "SKILL.md")
    "---\nname: declared-name\ndescription: A Skill in the wrong folder.\n---\nbody";
  (match
     Masc.Server_skill_snapshot_runtime.refresh_from_observation ~base_path
       (Runtime.config_observation
          ~path:(Filename.concat base_path "runtime.toml")
          "[skills]\n\
           resource-read-max-bytes = 16384\n\n\
           [[skills.sources]]\n\
           id = \"workspace\"\n\
           anchor = \"base-path\"\n\
           path = \"skills\"\n\
           access = \"read-write\"\n")
   with
   | Ok _ -> ()
   | Error error ->
       Alcotest.fail (Masc.Server_skill_snapshot_runtime.error_to_string error));
  let open Yojson.Safe.Util in
  Alcotest.(check string) "the refused document and its reason"
    {|[{"sourceId":"workspace","packageId":"directory-name","kind":"DOCUMENT_REJECTED","diagnostics":["SKILL.md name \"declared-name\" does not match directory \"directory-name\""]}]|}
    (exec_ok ~config ~allow_mutations:false
       "{ skills { ... on SkillCatalogReady { rejections { sourceId packageId \
        kind diagnostics } } } }"
     |> member "data" |> member "skills" |> member "rejections"
     |> Yojson.Safe.to_string)

(* 17. A Player is refused the reads of the workspace. *)
let test_player_is_refused_workspace_reads () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  List.iter
    (fun (label, q) ->
      let denied = exec_ok ~config ~caller:player q in
      let errs = denied |> member "errors" |> to_list in
      Alcotest.(check bool)
        ("player denied on Query." ^ label)
        true (List.length errs >= 1))
    [ ("workspaceMemoryContext", "{ workspaceMemoryContext { generatedAt } }")
    ; ("workspaceMemoryLedger", "{ workspaceMemoryLedger { status } }")
    ; ("tuiPreferences", "{ tuiPreferences { theme } }")
    ; ("wikiIndex", "{ wikiIndex { pagesTotal } }")
    ; ("wikiLog", "{ wikiLog { totalLines } }")
    ; ("wikiLint", "{ wikiLint { pagesTotal } }")
    ; ("wikiPage", "{ wikiPage(slug: \"ops\") { slug } }")
    ; ("wikiPages", "{ wikiPages(slugs: []) { id } }")
    ; ("wikiSearch", "{ wikiSearch(query: \"ops\") { query } }")
    ; ("worldMemory", "{ worldMemory { state } }")
    ; ("dashboardGate", "{ dashboardGate { generatedAt } }")
    ; ("sandboxes", "{ sandboxes { __typename } }")
    ; ("keeperCleanup", "{ keeperCleanup { results { keeper } } }")
    ; ("keeperSandbox", "{ keeperSandbox(keeper: \"alpha\") { __typename } }")
    ; ("runtimeResolved", "{ runtimeResolved { generatedAt } }")
    ; ("presets", "{ presets { presets { name } } }")
    ; ("preset", "{ preset(name: \"default\") { __typename } }")
    ; ("skills", "{ skills { __typename } }")
    ; ("runtimeMetrics", "{ runtimeMetrics { __typename } }")
    ; ("gateConnectors", "{ gateConnectors { connectorId } }")
    ; ( "gateConnectorNames"
      , "{ gateConnectorNames(connector: \"discord\", scope: CHANNEL) { connectorId } }" )
    ; ("gateSlackAppChannels", "{ gateSlackAppChannels(keeper: \"alpha\") { id } }")
    ; ( "keeperBoardAttention"
      , "{ keeperBoardAttention(keeper: \"alpha\") { keepers { keeperName } } }" )
    ; ( "keeperWaitingInventory"
      , "{ keeperWaitingInventory(keeper: \"alpha\") { keeperCount } }" )
    ; ( "keeperToolStats"
      , "{ keeperToolStats(keeper: \"alpha\") { totalEntries } }" )
    ; ( "keeperToolCalls"
      , "{ keeperToolCalls(keeper: \"alpha\") { count } }" )
    ; ( "keeperToolCallsByExecutionIds"
      , "{ keeperToolCallsByExecutionIds(keeper: \"alpha\", executionIds: [\"e1\"]) { tool } }" )
    ; ( "keeperTurnRecords"
      , "{ keeperTurnRecords(keeper: \"alpha\") { skippedRows } }" )
    ; ( "keeperFailedTurns"
      , "{ keeperFailedTurns(keepers: [\"alpha\"]) { hiddenKeepers } }" )
    ; ( "connectorTurns"
      , "{ connectorTurns(first: 1, keepers: [\"alpha\"]) { hiddenKeepers } }" )
    ; ( "keeperCheckpoints"
      , "{ keeperCheckpoints(keeper: \"alpha\") { keeper } }" )
    ; ("laneRuns", "{ laneRuns { runId } }")
    ; ("laneRunsPage", "{ laneRunsPage { count } }")
    ; ("laneRun", "{ laneRun(runId: \"run-1\") { __typename } }")
    ; ( "keeperMetrics"
      , "{ keeperMetrics(keeper: \"alpha\") { keeper } }" )
    ; ( "keeperPromptCaptures"
      , "{ keeperPromptCaptures(keeper: \"alpha\") { keeper } }" )
    ; ("taskLoop", "{ taskLoop(window: WEEK) { __typename } }")
    ; ("setupInventory", "{ setupInventory { integrations { id } } }")
    ; ("harnessHealth", "{ harnessHealth { generatedAt } }")
    ; ("prompts", "{ prompts { heldBack { key } } }")
    ; ("repositoryPulls", "{ repositoryPulls { repositoriesError } }")
    ; ("publishedArtifactChecks", "{ publishedArtifactChecks { __typename } }")
    ; ("runtimeConfigRaw", "{ runtimeConfigRaw { path } }")
    ; ("runtimeAccounts", "{ runtimeAccounts { label } }")
    ; ("modelSettings", "{ modelSettings { generatedAt } }")
    ; ("modelConnections", "{ modelConnections { found { label } } }")
    ; ( "verificationEvidence"
      , "{ verificationEvidence(taskId: \"t\", verificationId: \"v\") { taskId } }" )
    ; ("toolQuality", "{ toolQuality(windowHours: 24.0) { total } }")
    ; ("keeperEfficiency", "{ keeperEfficiency { month } }")
    ; ("keeperGatewaySpend", "{ keeperGatewaySpend(days: 1) { daysWithRows } }")
    ; ("candleLedger", "{ candleLedger { __typename } }")
    ; ( "goalCandle"
      , "{ goalCandle(goalId: \"g1\", expectedBasePath: \"/tmp\", expectedMascRoot: \"/tmp/.masc\") { __typename } }" )
    ; ("dashboardTools", "{ dashboardTools { __typename } }")
    ; ("providerUsageHistory", "{ providerUsageHistory { __typename } }")
    ; ("dashboardLogs", "{ dashboardLogs { returned } }")
    ; ("keeperSandboxLogs", "{ keeperSandboxLogs(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryFacts", "{ keeperMemoryFacts(keeper: \"alpha\") { keeper } }")
    ; ("keeperMemoryJournal", "{ keeperMemoryJournal(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryOsInternals", "{ keeperMemoryOsInternals(keeper: \"alpha\") { keeper } }")
    ; ("keeperPersonalMemory", "{ keeperPersonalMemory(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryHealth", "{ keeperMemoryHealth { schema } }")
    ; ("memoryDiff", "{ memoryDiff(scope: WORLD) { __typename } }")
    ; ("goalConfirmation", "{ goalConfirmation(goalId: \"g1\") { __typename } }")
    ; ("configSchema", "{ configSchema(target: \"runtime\") { __typename } }")
    ; ("taskInspection", "{ taskInspection(taskId: \"t1\") { __typename } }")
    ; ("laneAddons", "{ laneAddons { __typename } }")
    ; ("laneAddonAsks", "{ laneAddonAsks { __typename } }")
    ; ("laneAddonPackageCatalog", "{ laneAddonPackageCatalog { __typename } }")
    ; ( "laneAddonPackagePreview"
      , "{ laneAddonPackagePreview(manifestPath: \"lane.toml\") { __typename } }" )
    ; ( "laneAddonDeclaration"
      , "{ laneAddonDeclaration(sourcePath: \"demo.toml\") { __typename } }" )
    ; ("laneAddonSlice", "{ laneAddonSlice { __typename } }")
    ; ( "laneAddonActionStatus"
      , "{ laneAddonActionStatus(instanceId: \"i1\", requestId: \"r1\") { __typename } }" )
    ]

(* 18. Query.taskLoop(window: $window) accepts JSON string enum variables
       ({"window": "WEEK"}), computes loop metrics, rejects unknown enum
       strings, and projects store read failures as TaskLoopUnreadable. *)
let test_task_loop_query_and_enum_variable () =
  let query =
    {|query TaskLoopByWindow($window: TaskLoopWindow!) {
        taskLoop(window: $window) {
          __typename
          ... on TaskLoopSnapshot {
            windowDays
            generatedAt
            windowStart
            windowEnd
            approved
            rejected
            submitToVerdict { samples p50Seconds p90Seconds }
            verdictsWithoutSubmission
            rejectionToNextMove { samples p50Seconds p90Seconds }
            rejectionToResubmission { samples p50Seconds p90Seconds }
            afterRejection { resubmitted released cancelled completed unanswered }
            unreadableRows
          }
          ... on TaskLoopUnreadable {
            windowDays
            generatedAt
            error
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  with_workspace (fun ~base_path ~config ->
    let events_dir =
      Dated_jsonl.Store.(at (root_of_base_path ~base_path) Root.Events)
    in
    let store = Dated_jsonl.open_store events_dir in
    let now = Unix.gettimeofday () in
    let module K = Workspace_task_loop_event.Key in
    Dated_jsonl.append store
      (`Assoc
         [ (K.event_type, `String Workspace_task_loop_event.transition_type)
         ; (K.recorded_at, `String (Masc_domain.iso8601_of_unix_seconds (now -. 120.0)))
         ; (K.transition_task, `String "task-gql-loop-1")
         ; (K.from_status, `String (Masc_domain.Task_status_tag.to_string In_progress))
         ; (K.to_status, `String (Masc_domain.Task_status_tag.to_string Awaiting_verification))
         ]);
    Dated_jsonl.append store
      (`Assoc
         [ (K.event_type, `String Workspace_task_loop_event.verdict_type)
         ; (K.recorded_at, `String (Masc_domain.iso8601_of_unix_seconds (now -. 30.0)))
         ; (K.verdict_task, `String "task-gql-loop-1")
         ; (K.verdict, `String (Masc_domain.Completion_verdict_tag.to_string Approved))
         ]);
    let json =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "WEEK") ])
        query
    in
    Alcotest.(check bool) "no errors for WEEK variable" true
      (member "errors" json = `Null);
    let loop = json |> member "data" |> member "taskLoop" in
    Alcotest.(check string) "snapshot typename" "TaskLoopSnapshot"
      (loop |> member "__typename" |> to_string);
    Alcotest.(check int) "WEEK windowDays" 7
      (loop |> member "windowDays" |> to_int);
    Alcotest.(check int) "approved count" 1
      (loop |> member "approved" |> to_int);
    Alcotest.(check int) "rejected count" 0
      (loop |> member "rejected" |> to_int);
    Alcotest.(check int) "submitToVerdict samples" 1
      (loop |> member "submitToVerdict" |> member "samples" |> to_int);
    Alcotest.(check int) "verdictsWithoutSubmission" 0
      (loop |> member "verdictsWithoutSubmission" |> to_int);
    Alcotest.(check bool) "rejectionToNextMove null" true
      (loop |> member "rejectionToNextMove" = `Null);
    Alcotest.(check int) "unreadableRows" 0
      (loop |> member "unreadableRows" |> to_int);
    let day_json =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "DAY") ])
        query
    in
    Alcotest.(check int) "DAY windowDays" 1
      (day_json |> member "data" |> member "taskLoop" |> member "windowDays"
       |> to_int);
    let month_json =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "MONTH") ])
        query
    in
    Alcotest.(check int) "MONTH windowDays" 30
      (month_json |> member "data" |> member "taskLoop" |> member "windowDays"
       |> to_int);
    let bad_var =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "YEAR") ])
        query
    in
    Alcotest.(check bool) "invalid enum variable produces error" true
      (List.length (bad_var |> member "errors" |> to_list) >= 1));
  with_workspace (fun ~base_path ~config ->
    let events_dir =
      Dated_jsonl.Store.(dir (at (root_of_base_path ~base_path) Root.Events))
    in
    cleanup_dir events_dir;
    mkdir_p events_dir;
    let tm = Unix.gmtime (Unix.gettimeofday ()) in
    let month_name = Printf.sprintf "%04d-%02d" (tm.tm_year + 1900) (tm.tm_mon + 1) in
    write_raw (Filename.concat events_dir month_name) "not-a-directory";
    let json =
      exec_ok ~config ~allow_mutations:false
        ~variables_json:(`Assoc [ ("window", `String "WEEK") ])
        query
    in
    Alcotest.(check bool) "unreadable returns union not top-level error" true
      (member "errors" json = `Null);
    let unreadable = json |> member "data" |> member "taskLoop" in
    Alcotest.(check string) "unreadable typename" "TaskLoopUnreadable"
      (unreadable |> member "__typename" |> to_string);
    Alcotest.(check int) "unreadable windowDays" 7
      (unreadable |> member "windowDays" |> to_int);
    Alcotest.(check bool) "unreadable error non-empty" true
      (String.length (unreadable |> member "error" |> to_string) > 0))

(* 19. Query.harnessHealth exposes closed rail/gate/decision enums, exact
       calibration math, modelIdentityObservation, and separate decision+reason. *)
(* Query.gateToolEvents: an absent window is one hour, a window outside
   [5, 1440] is clamped to it, and the approval queue is a union whose
   readable member carries the depth. *)
let test_gate_tool_events_query () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.gateToolEvents as CanReadState" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "gateToolEvents"
         && perm = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions);
  let window_minutes ?variables_json () =
    exec_ok ~config ?variables_json
      "query Window($w: Int) { gateToolEvents(windowMinutes: $w) { \
       windowMinutes } }"
    |> member "data" |> member "gateToolEvents" |> member "windowMinutes"
    |> to_int
  in
  let with_window w = `Assoc [ ("w", `Int w) ] in
  Alcotest.(check int) "an absent window is one hour" 60 (window_minutes ());
  Alcotest.(check int)
    "a window below the floor is clamped to it" 5
    (window_minutes ~variables_json:(with_window 1) ());
  Alcotest.(check int)
    "a window above the ceiling is clamped to it" 1440
    (window_minutes ~variables_json:(with_window 99999) ());
  Alcotest.(check int)
    "a window in range is kept" 180
    (window_minutes ~variables_json:(with_window 180) ());
  let queue =
    exec_ok ~config
      "{ gateToolEvents { approvalQueue { __typename ... on GateApprovalQueue \
       { depth } } } }"
    |> member "data" |> member "gateToolEvents" |> member "approvalQueue"
  in
  Alcotest.(check string)
    "a readable queue is the GateApprovalQueue member" "GateApprovalQueue"
    (queue |> member "__typename" |> to_string);
  Alcotest.(check int)
    "a fresh workspace has no pending approval" 0
    (queue |> member "depth" |> to_int)

let test_harness_health_query () =
  with_workspace @@ fun ~base_path ~config ->
  let query =
    {|query HarnessHealth($since: String, $until: String) {
        harnessHealth(since: $since, until: $until) {
          generatedAt
          scopeNote
          overview {
            evaluatorStatus
            lastSignalAt
            staleAt
            fallbackRatio
          }
          calibration {
            totalVerdicts
            approveCount
            rejectCount
            gateDistribution { gate count }
            labeledCount
            falsePositiveCount
            falseNegativeCount
            agreementRate
            fallbackCount
            verdictsWithGeneratorRuntime
            distinctRuntimeCount
            distinctRuntimeRate
            modelIdentityObservation {
              observedVerdictCount
              unobservedVerdictCount
              sameModelIdentityCount
              distinctModelIdentityCount
              distinctModelIdentityRate
              unobservedCauses { producer evaluator both }
            }
            recentFallbackReasons
            unreadableRecordCount
          }
          recentVerdicts {
            timestamp
            taskId
            taskTitle
            agentName
            gate
            decision
            reason
            evaluatorRuntime
            fallbackReason
            notesHash
          }
          recentVerdictsUnreadableCount
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let empty_snap =
    exec_ok ~config ~allow_mutations:false query
    |> member "data" |> member "harnessHealth"
  in
  Alcotest.(check string) "empty status IDLE" "IDLE"
    (empty_snap |> member "overview" |> member "evaluatorStatus" |> to_string);
  Alcotest.(check int) "empty totalVerdicts" 0
    (empty_snap |> member "calibration" |> member "totalVerdicts" |> to_int);
  Alcotest.(check bool) "empty distinctRuntimeRate null" true
    (empty_snap |> member "calibration" |> member "distinctRuntimeRate" = `Null);
  let module Review = Masc.Task.Anti_rationalization in
  let req1 : Review.review_request =
    {
      task_title = "approve case";
      task_description = "desc";
      task_id = "task-hh-1";
      completion_notes = "notes-1";
      agent_name = "producer-a";
      evidence_refs = [];
      evidence_images = [];
    }
  in
  let res1 : Review.review_result =
    {
      verdict = Some (Review.Approve "verified:ok");
      evaluator_runtime = "judge-rt";
      generator_runtime = Some "prod-rt";
      evaluator_execution = None;
      gate = Review.Structured_tool;
      fallback_reason = None;
      retryable_runtimes = [];
      model_absent_runtimes = [];
    }
  in
  Masc.Eval_calibration.record_verdict ~base_path ~task_id:"task-hh-1"
    ~req:req1 ~result:res1 ();
  let req2 : Review.review_request =
    {
      task_title = "reject case";
      task_description = "desc";
      task_id = "task-hh-2";
      completion_notes = "notes-2";
      agent_name = "producer-b";
      evidence_refs = [];
      evidence_images = [];
    }
  in
  let res2 : Review.review_result =
    {
      verdict = Some (Review.Reject { reason = "missing proof"; flaws = None });
      evaluator_runtime = "judge-rt";
      generator_runtime = Some "judge-rt";
      evaluator_execution = None;
      gate = Review.Invalid_verdict;
      fallback_reason = Some "parse failed";
      retryable_runtimes = [];
      model_absent_runtimes = [];
    }
  in
  Masc.Eval_calibration.record_verdict ~base_path ~task_id:"task-hh-2"
    ~req:req2 ~result:res2 ();
  let hash1 =
    Masc.Eval_calibration.notes_hash ~task_title:req1.task_title
      ~notes:req1.completion_notes
  in
  Masc.Eval_calibration.record_human_label ~base_path ~notes_hash:hash1
    ~human_verdict:Masc.Eval_calibration.Reject_label ~labeler:"op-1"
    ~reason:"actually incomplete";
  Graphql_api.invalidate_harness_health_cache ~base_path ();
  let snap =
    exec_ok ~config ~allow_mutations:false query
    |> member "data" |> member "harnessHealth"
  in
  let overview = snap |> member "overview" in
  let cal = snap |> member "calibration" in
  Alcotest.(check string) "status HEALTHY at 0.5 fallback ratio" "HEALTHY"
    (overview |> member "evaluatorStatus" |> to_string);
  Alcotest.(check (float 1e-6)) "fallbackRatio 0.5" 0.5
    (overview |> member "fallbackRatio" |> to_float);
  Alcotest.(check (float 1e-6)) "distinctRuntimeRate 0.5" 0.5
    (cal |> member "distinctRuntimeRate" |> to_float);
  Alcotest.(check int) "totalVerdicts" 2 (cal |> member "totalVerdicts" |> to_int);
  Alcotest.(check int) "approveCount" 1 (cal |> member "approveCount" |> to_int);
  Alcotest.(check int) "rejectCount" 1 (cal |> member "rejectCount" |> to_int);
  Alcotest.(check int) "fallbackCount" 1 (cal |> member "fallbackCount" |> to_int);
  Alcotest.(check int) "labeledCount" 1 (cal |> member "labeledCount" |> to_int);
  Alcotest.(check int) "falsePositiveCount" 1
    (cal |> member "falsePositiveCount" |> to_int);
  Alcotest.(check int) "falseNegativeCount" 0
    (cal |> member "falseNegativeCount" |> to_int);
  Alcotest.(check (float 1e-6)) "agreementRate" 0.0
    (cal |> member "agreementRate" |> to_float);
  Alcotest.(check (list (pair string int))) "gateDistribution sorted"
    [ ("INVALID_VERDICT", 1); ("STRUCTURED_TOOL", 1) ]
    (cal |> member "gateDistribution" |> to_list
     |> List.map (fun g -> (g |> member "gate" |> to_string, g |> member "count" |> to_int)));
  Alcotest.(check (list string)) "recentFallbackReasons" [ "parse failed" ]
    (cal |> member "recentFallbackReasons" |> to_list |> List.map to_string);
  Alcotest.(check int) "unobserved both count" 2
    (cal |> member "modelIdentityObservation" |> member "unobservedCauses"
     |> member "both" |> to_int);
  let recent = snap |> member "recentVerdicts" |> to_list in
  Alcotest.(check int) "2 recentVerdicts" 2 (List.length recent);
  let find_verdict tid =
    match
      List.find_opt
        (fun r -> String.equal (r |> member "taskId" |> to_string) tid)
        recent
    with
    | Some r -> r
    | None -> Alcotest.failf "missing verdict %s" tid
  in
  let v1 = find_verdict "task-hh-1" in
  Alcotest.(check string) "v1 decision APPROVE" "APPROVE"
    (v1 |> member "decision" |> to_string);
  Alcotest.(check string) "v1 reason preserves colon" "verified:ok"
    (v1 |> member "reason" |> to_string);
  Alcotest.(check string) "v1 gate STRUCTURED_TOOL" "STRUCTURED_TOOL"
    (v1 |> member "gate" |> to_string);
  let v2 = find_verdict "task-hh-2" in
  Alcotest.(check string) "v2 decision REJECT" "REJECT"
    (v2 |> member "decision" |> to_string);
  Alcotest.(check string) "v2 reason" "missing proof"
    (v2 |> member "reason" |> to_string);
  Alcotest.(check string) "v2 gate INVALID_VERDICT" "INVALID_VERDICT"
    (v2 |> member "gate" |> to_string);
  Alcotest.(check (option string)) "v2 fallbackReason" (Some "parse failed")
    (v2 |> member "fallbackReason" |> to_string_option);
  let empty_window =
    exec_ok ~config ~allow_mutations:false
      ~variables_json:
        (`Assoc
           [ ("since", `String "2020-01-01")
           ; ("until", `String "2020-01-02")
           ])
      query
    |> member "data" |> member "harnessHealth"
  in
  Alcotest.(check int) "out-of-range window has 0 verdicts" 0
    (empty_window |> member "calibration" |> member "totalVerdicts" |> to_int)

(* Two runtime names can serve one model, and one name can change its model, so
   the pairs are compared by the response identities the ledger recorded. A
   pair with a missing side stays unobserved and leaves the rate alone. *)
let test_harness_health_model_identity_pairs () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let module Review = Masc.Task.Anti_rationalization in
  let identity ~actor ~runtime_id ~model_id suffix =
    ok_or_fail "response identity"
      (Runtime_response_identity.make ~execution_id:("execution-" ^ suffix)
         ~actor ~runtime_id ~response_id:("response-" ^ suffix)
         ~provider_id:"provider" ~model_id ~tool_use_id:("call-" ^ suffix)
         ~provider_turn:1 ~source_tool_use_ordinal:0)
  in
  let producer =
    identity ~actor:"producer-a" ~runtime_id:"producer-alias"
      ~model_id:"model-a" "producer"
  in
  let same =
    identity ~actor:"judge" ~runtime_id:"other-alias" ~model_id:"model-a" "same"
  in
  let changed =
    identity ~actor:"judge" ~runtime_id:"producer-alias" ~model_id:"model-b"
      "changed"
  in
  let fallback =
    identity ~actor:"judge" ~runtime_id:"fallback-winner" ~model_id:"model-b"
      "fallback"
  in
  let record task_id ?producer_execution ?evaluator_execution evaluator_runtime =
    let req : Review.review_request =
      { task_title = task_id
      ; task_description = "desc"
      ; task_id
      ; completion_notes = "notes"
      ; agent_name = "producer-a"
      ; evidence_refs = []
      ; evidence_images = []
      }
    in
    let result : Review.review_result =
      { verdict = Some (Review.Approve "")
      ; evaluator_runtime
      ; generator_runtime = None
      ; evaluator_execution
      ; gate = Review.Structured_tool
      ; fallback_reason = None
      ; retryable_runtimes = []
      ; model_absent_runtimes = []
      }
    in
    Masc.Eval_calibration.record_verdict ?producer_execution ~base_path ~task_id
      ~req ~result ()
  in
  record "same-model-two-aliases" ~producer_execution:producer
    ~evaluator_execution:same "other-alias";
  record "same-alias-changed-model" ~producer_execution:producer
    ~evaluator_execution:changed "producer-alias";
  record "fallback-winner" ~producer_execution:producer
    ~evaluator_execution:fallback "fallback-winner";
  record "producer-missing" ~evaluator_execution:same "other-alias";
  record "judge-missing" ~producer_execution:producer "other-alias";
  record "both-missing" "other-alias";
  Graphql_api.invalidate_harness_health_cache ~base_path ();
  let observation =
    exec_ok ~config ~allow_mutations:false
      "{ harnessHealth { calibration { modelIdentityObservation { \
       observedVerdictCount unobservedVerdictCount sameModelIdentityCount \
       distinctModelIdentityCount distinctModelIdentityRate unobservedCauses { \
       producer evaluator both } } } } }"
    |> member "data" |> member "harnessHealth" |> member "calibration"
    |> member "modelIdentityObservation"
  in
  let count name = observation |> member name |> to_int in
  Alcotest.(check int) "complete pairs" 3 (count "observedVerdictCount");
  Alcotest.(check int) "incomplete pairs" 3 (count "unobservedVerdictCount");
  Alcotest.(check int) "one model behind two names" 1
    (count "sameModelIdentityCount");
  Alcotest.(check int) "a changed model and a fallback winner" 2
    (count "distinctModelIdentityCount");
  Alcotest.(check (float 1e-6)) "the rate is over complete pairs" (2. /. 3.)
    (observation |> member "distinctModelIdentityRate" |> to_number);
  List.iter
    (fun side ->
      Alcotest.(check int) (side ^ " missing") 1
        (observation |> member "unobservedCauses" |> member side |> to_int))
    [ "producer"; "evaluator"; "both" ]

let test_verification_summary_query () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.verificationSummary as CanReadState"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "verificationSummary"
         && perm = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions);
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let summary =
    exec_ok ~config ~caller:worker
      "{ verificationSummary { __typename ... on VerificationSummary { total \
       unreadable { path detail } fdObservation { processExhaustionTotal \
       lastExhaustionAt } } } }"
    |> member "data" |> member "verificationSummary"
  in
  Alcotest.(check string)
    "a signed-in reader gets the summary member" "VerificationSummary"
    (summary |> member "__typename" |> to_string);
  Alcotest.(check int)
    "a fresh store holds no request" 0
    (summary |> member "total" |> to_int);
  Alcotest.(check int)
    "and no unreadable file" 0
    (summary |> member "unreadable" |> to_list |> List.length);
  Alcotest.(check bool)
    "the fd observation counts are non-negative" true
    (summary |> member "fdObservation" |> member "processExhaustionTotal"
     |> to_int >= 0);
  let player =
    { (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.role = Masc_domain.Player }
  in
  let denied =
    exec_ok ~config ~caller:player "{ verificationSummary { __typename } }"
  in
  Alcotest.(check bool)
    "a Player is refused" true
    (List.length (denied |> member "errors" |> to_list) >= 1)

let test_verification_requests_task_id_filter () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let output task_title =
    `Assoc
      [ ("required_artifacts", `List [])
      ; ("submitted_evidence", `List [])
      ; ("task_title", `String task_title)
      ]
  in
  ignore
    (ok_or_fail "create ver-alpha"
       (Masc.Verification.create_request ~base_path ~task_id:"task-alpha"
          ~output:(output "Alpha task") ~criteria:[ "alpha green" ]
          ~worker:"keeper-a" ~request_id:"ver-alpha" ()));
  ignore
    (ok_or_fail "create ver-beta"
       (Masc.Verification.create_request ~base_path ~task_id:"task-beta"
          ~output:(output "Beta task") ~criteria:[ "beta green" ]
          ~worker:"keeper-b" ~request_id:"ver-beta" ()));
  let request_ids_of json =
    Alcotest.(check int) "no GraphQL errors" 0
      (match json |> member "errors" with
       | `Null -> 0
       | e -> List.length (to_list e));
    json |> member "data" |> member "verificationRequests"
    |> member "requests" |> to_list
    |> List.map (fun r ->
           ( r |> member "requestId" |> to_string
           , r |> member "taskId" |> to_string ))
  in
  let inline =
    exec_ok ~config
      "{ verificationRequests(view: ALL, taskId: \"task-alpha\") { truncated \
       requests { requestId taskId } } }"
  in
  Alcotest.(check (list (pair string string)))
    "inline taskId returns only matching request"
    [ ("ver-alpha", "task-alpha") ] (request_ids_of inline);
  let var_query =
    "query Q($tid: String) { verificationRequests(view: ALL, taskId: $tid) { \
     truncated requests { requestId taskId } } }"
  in
  let trimmed =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("tid", `String "  task-beta  ") ])
      var_query
  in
  Alcotest.(check (list (pair string string)))
    "surrounding whitespace on taskId is trimmed"
    [ ("ver-beta", "task-beta") ] (request_ids_of trimmed);
  let blank =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("tid", `String "   ") ])
      var_query
  in
  Alcotest.(check (list string))
    "whitespace-only taskId acts as unfiltered"
    [ "ver-alpha"; "ver-beta" ]
    (request_ids_of blank |> List.map fst |> List.sort String.compare);
  let missing =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("tid", `String "task-missing") ])
      var_query
  in
  Alcotest.(check (list (pair string string)))
    "unknown taskId returns empty page" [] (request_ids_of missing)

let test_verification_requests_total_and_required_artifacts_error () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let valid_output task_title artifacts =
    `Assoc
      [ ("required_artifacts", `List (List.map (fun s -> `String s) artifacts))
      ; ("submitted_evidence", `List [])
      ; ("task_title", `String task_title)
      ]
  in
  let malformed_artifacts_output =
    `Assoc
      [ ("required_artifacts", `Int 42)
      ; ("submitted_evidence", `List [])
      ; ("task_title", `String "Malformed artifacts task")
      ]
  in
  ignore
    (ok_or_fail "create ver-a1"
       (Masc.Verification.create_request ~base_path ~task_id:"task-alpha"
          ~output:(valid_output "Alpha 1" [ "plan.md" ])
          ~criteria:[ "a1 green" ] ~worker:"keeper-a" ~request_id:"ver-a1" ()));
  ignore
    (ok_or_fail "create ver-a2"
       (Masc.Verification.create_request ~base_path ~task_id:"task-alpha"
          ~output:(valid_output "Alpha 2" [ "plan.md" ])
          ~criteria:[ "a2 green" ] ~worker:"keeper-a" ~request_id:"ver-a2" ()));
  ignore
    (ok_or_fail "create ver-b1"
       (Masc.Verification.create_request ~base_path ~task_id:"task-beta"
          ~output:malformed_artifacts_output
          ~criteria:[ "b1 green" ] ~worker:"keeper-b" ~request_id:"ver-b1" ()));
  let run_page query =
    let json = exec_ok ~config query in
    Alcotest.(check int) "no GraphQL errors" 0
      (match json |> member "errors" with
       | `Null -> 0
       | e -> List.length (to_list e));
    json |> member "data" |> member "verificationRequests"
  in
  let unfiltered_page =
    run_page
      "{ verificationRequests(view: ALL, limit: 2) { total truncated requests { requestId } } }"
  in
  Alcotest.(check int) "unfiltered total counts all 3 requests" 3
    (unfiltered_page |> member "total" |> to_int);
  Alcotest.(check bool) "unfiltered limit=2 is truncated" true
    (unfiltered_page |> member "truncated" |> to_bool);
  Alcotest.(check int) "unfiltered limit=2 returns 2 rows" 2
    (unfiltered_page |> member "requests" |> to_list |> List.length);
  let alpha_first_page =
    run_page
      "{ verificationRequests(view: ALL, taskId: \"task-alpha\", limit: 1) { \
       total truncated requests { requestId requiredArtifacts \
       requiredArtifactsError submittedEvidenceError evidenceProjectionError } } }"
  in
  Alcotest.(check int) "task-alpha total counts both matching requests" 2
    (alpha_first_page |> member "total" |> to_int);
  Alcotest.(check bool) "task-alpha limit=1 is truncated" true
    (alpha_first_page |> member "truncated" |> to_bool);
  (match alpha_first_page |> member "requests" |> to_list with
   | [ row ] ->
       Alcotest.(check (list string)) "valid request preserves requiredArtifacts"
         [ "plan.md" ]
         (row |> member "requiredArtifacts" |> to_list |> List.map to_string);
       Alcotest.(check (option string)) "valid request has null requiredArtifactsError"
         None (row |> member "requiredArtifactsError" |> to_string_option);
       Alcotest.(check (option string)) "valid request has null submittedEvidenceError"
         None (row |> member "submittedEvidenceError" |> to_string_option);
       Alcotest.(check (option string)) "valid request has null evidenceProjectionError"
         None (row |> member "evidenceProjectionError" |> to_string_option)
   | rows ->
       Alcotest.failf "expected 1 task-alpha row, got %d" (List.length rows));
  let alpha_second_page =
    run_page
      "{ verificationRequests(view: ALL, taskId: \"task-alpha\", limit: 1, offset: 1) { \
       total truncated requests { requestId } } }"
  in
  Alcotest.(check int) "task-alpha offset=1 keeps total=2" 2
    (alpha_second_page |> member "total" |> to_int);
  Alcotest.(check bool) "task-alpha offset=1 limit=1 is not truncated" false
    (alpha_second_page |> member "truncated" |> to_bool);
  let beta_page =
    run_page
      "{ verificationRequests(view: ALL, taskId: \"task-beta\") { \
       total truncated requests { requestId requiredArtifacts \
       requiredArtifactsError submittedEvidenceError evidenceProjectionError } } }"
  in
  Alcotest.(check int) "task-beta total is 1" 1
    (beta_page |> member "total" |> to_int);
  Alcotest.(check bool) "task-beta is not truncated" false
    (beta_page |> member "truncated" |> to_bool);
  (match beta_page |> member "requests" |> to_list with
   | [ row ] ->
       Alcotest.(check (list string)) "malformed required_artifacts projects empty list"
         [] (row |> member "requiredArtifacts" |> to_list |> List.map to_string);
       let expected_err =
         Some
           "malformed current-schema field \"required_artifacts\": expected an array of strings"
       in
       Alcotest.(check (option string)) "requiredArtifactsError surfaces malformed field"
         expected_err
         (row |> member "requiredArtifactsError" |> to_string_option);
       Alcotest.(check (option string)) "submittedEvidenceError remains null"
         None (row |> member "submittedEvidenceError" |> to_string_option);
       Alcotest.(check (option string)) "evidenceProjectionError matches aggregate"
         expected_err
         (row |> member "evidenceProjectionError" |> to_string_option)
   | rows ->
       Alcotest.failf "expected 1 task-beta row, got %d" (List.length rows));
  let missing_page =
    run_page
      "{ verificationRequests(view: ALL, taskId: \"task-missing\") { \
       total truncated requests { requestId } } }"
  in
  Alcotest.(check int) "missing taskId has total=0" 0
    (missing_page |> member "total" |> to_int);
  Alcotest.(check bool) "missing taskId is not truncated" false
    (missing_page |> member "truncated" |> to_bool)

let test_repositories_and_repository_pulls_fields () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let repo : Repo_manager_types.repository =
    {
      id = "repo-b1b";
      name = "MASC";
      url = "https://github.com/example/masc";
      local_path = "repos/masc";
      aliases = [ "work"; "main-repo" ];
      default_branch = "main";
      keepers = [ "alpha" ];
      status = Repo_manager_types.Active;
      auto_sync = true;
      sync_interval = 420;
      created_at = 1790000000L;
      updated_at = 1790000123L;
    }
  in
  ok_or_fail "save repository" (Repo_store.save_all ~base_path [ repo ]);
  let repos_resp =
    exec_ok ~config
      "{ repositories { id repositoryId name syncInterval updatedAt aliases } }"
  in
  Alcotest.(check int) "repositories has no errors" 0
    (match repos_resp |> member "errors" with
     | `Null -> 0
     | e -> List.length (to_list e));
  let rows = repos_resp |> member "data" |> member "repositories" |> to_list in
  Alcotest.(check int) "one repository returned" 1 (List.length rows);
  let row = List.hd rows in
  let node_id = Graphql_node_ref.(encode (Repository "repo-b1b")) in
  Alcotest.(check string) "repo id" node_id (row |> member "id" |> to_string);
  let read_node () =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String node_id) ])
      "query Q($id: ID!) { node(id: $id) { ... on Repository { id repositoryId \
       name syncInterval updatedAt aliases } } }"
  in
  Alcotest.(check string) "node gives the listed row"
    (Yojson.Safe.to_string row)
    (read_node () |> member "data" |> member "node" |> Yojson.Safe.to_string);
  Alcotest.(check string) "repo repositoryId" "repo-b1b"
    (row |> member "repositoryId" |> to_string);
  Alcotest.(check int) "repo syncInterval" 420
    (row |> member "syncInterval" |> to_int);
  Alcotest.(check (float 0.0)) "repo updatedAt" 1790000123.0
    (row |> member "updatedAt" |> to_float);
  Alcotest.(check (list string)) "repo aliases" [ "work"; "main-repo" ]
    (row |> member "aliases" |> to_list |> List.map to_string);
  let error_messages json =
    match json |> member "errors" with
    | `Null -> []
    | errors ->
        to_list errors |> List.map (fun e -> e |> member "message" |> to_string)
  in
  Fs_compat.save_file (Config_dir_resolver.repositories_toml_path ~base_path) "[repository";
  let unreadable_list = exec_ok ~config "{ repositories { id } }" in
  let unreadable_node = read_node () in
  Alcotest.(check bool) "an unreadable file is an error, not a missing one" true
    (error_messages unreadable_list <> []);
  Alcotest.(check (list string)) "node fails as the list does"
    (error_messages unreadable_list) (error_messages unreadable_node);
  ok_or_fail "save repository again" (Repo_store.save_all ~base_path [ repo ]);
  let prev = Masc.Repository_pulls.current () in
  Fun.protect
    ~finally:(fun () -> Masc.Repository_pulls.publish prev)
    (fun () ->
      let pulls_query =
        "{ repositoryPulls { keepers { __typename ... on PullsKeepersNotListed \
         { notListed } ... on PullsKeepersListed { listed } ... on \
         PullsKeepersListFailed { reason } } } }"
      in
      let read_keepers keepers =
        Masc.Repository_pulls.publish
          { Masc.Repository_pulls.initial with keepers };
        let resp = exec_ok ~config pulls_query in
        Alcotest.(check int) "repositoryPulls has no errors" 0
          (match resp |> member "errors" with
           | `Null -> 0
           | e -> List.length (to_list e));
        resp |> member "data" |> member "repositoryPulls" |> member "keepers"
      in
      let not_listed = read_keepers Masc.Repository_pulls.Keepers_not_listed in
      Alcotest.(check string) "not_listed typename" "PullsKeepersNotListed"
        (not_listed |> member "__typename" |> to_string);
      Alcotest.(check bool) "notListed flag" true
        (not_listed |> member "notListed" |> to_bool);
      let listed =
        read_keepers (Masc.Repository_pulls.Keepers_listed [ "secret-keeper" ])
      in
      Alcotest.(check string) "listed typename" "PullsKeepersListed"
        (listed |> member "__typename" |> to_string);
      Alcotest.(check bool) "listed flag" true
        (listed |> member "listed" |> to_bool);
      let failed =
        read_keepers
          (Masc.Repository_pulls.Keepers_list_failed "permission denied")
      in
      Alcotest.(check string) "list_failed typename" "PullsKeepersListFailed"
        (failed |> member "__typename" |> to_string);
      Alcotest.(check string) "list_failed reason" "permission denied"
        (failed |> member "reason" |> to_string))

(* The rows of [Query.repositoryPulls]. An author is a Keeper only while the
   Keeper list is read and the names are equal, and a pull request whose reviews
   were not read does not answer that nobody reviewed it. *)
let test_repository_pulls_rows () =
  let module Pulls = Masc.Repository_pulls in
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let pull ~number ~author ~mergeable ~reviews : Pulls.pull_request =
    { repo_slug = "example/masc"
    ; number
    ; draft = false
    ; checks = Pulls.Checks_passing
    ; review = Pulls.Review_waiting
    ; mergeable
    ; author
    ; title = None
    ; head_oid = Some "head"
    ; reviews
    }
  in
  let review verdict commit_oid : Pulls.latest_review =
    { reviewer = Pulls.Actor_absent; verdict; commit_oid = Some commit_oid }
  in
  let read ~truncated reviews = Pulls.Reviews_read { reviews; truncated } in
  let pulls =
    [ pull ~number:1 ~author:(Some "edgar") ~mergeable:Pulls.Mergeable
        ~reviews:
          (read ~truncated:false
             [ review (Pulls.Verdict_unrecognized "SOMETHING_NEW") "head" ])
    ; pull ~number:2 ~author:(Some "Edgar") ~mergeable:Pulls.Conflicting
        ~reviews:(read ~truncated:false [ review Pulls.Verdict_approved "old" ])
    ; pull ~number:3 ~author:None ~mergeable:Pulls.Mergeable_unknown
        ~reviews:(read ~truncated:true [])
    ; pull ~number:4 ~author:(Some "edgar") ~mergeable:Pulls.Mergeable
        ~reviews:Pulls.Reviews_not_read
    ]
  in
  let rows keepers =
    Pulls.publish
      { Pulls.initial with
        keepers
      ; repositories =
          [ { Pulls.repository_id = "masc"
            ; url = "https://github.com/example/masc.git"
            ; slug = Some "example/masc"
            ; pulls =
                Pulls.Pulls_read { observed_at = 1.; pulls; undecodable = 0 }
            }
          ]
      };
    exec_ok ~config
      "{ repositoryPulls { repositories { pulls { ... on PullsRead { pulls { \
       number keeper mergeable headReview } } } } } }"
    |> member "data" |> member "repositoryPulls" |> member "repositories"
    |> index 0 |> member "pulls" |> member "pulls" |> to_list
  in
  let keeper row = row |> member "keeper" |> to_string_option in
  let text field row = row |> member field |> to_string in
  let previous = Pulls.current () in
  Fun.protect
    ~finally:(fun () -> Pulls.publish previous)
    (fun () ->
      let listed = rows (Pulls.Keepers_listed [ "edgar" ]) in
      Alcotest.(check (list int)) "every pull request, in order" [ 1; 2; 3; 4 ]
        (List.map (fun row -> row |> member "number" |> to_int) listed);
      Alcotest.(check (list (option string))) "only the exact name is a Keeper"
        [ Some "edgar"; None; None; Some "edgar" ]
        (List.map keeper listed);
      Alcotest.(check (list string)) "whether each one merges"
        [ "MERGEABLE"; "CONFLICTING"; "UNKNOWN"; "MERGEABLE" ]
        (List.map (text "mergeable") listed);
      Alcotest.(check (list string)) "a review counts by its commit alone"
        [ "REVIEWED_ON_HEAD"
        ; "NOT_REVIEWED_ON_HEAD"
        ; "REVIEW_HISTORY_INCOMPLETE"
        ; "UNKNOWN"
        ]
        (List.map (text "headReview") listed);
      Alcotest.(check (list (option string)))
        "no author is a Keeper while the Keeper list is unread"
        [ None; None; None; None ]
        (List.map keeper (rows (Pulls.Keepers_list_failed "permission denied"))))

let test_harness_health_validation_and_cache () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let query =
    {|query HarnessHealthWindow($since: String, $until: String) {
        harnessHealth(since: $since, until: $until) {
          calibration {
            totalVerdicts
            labeledCount
          }
        }
      }|}
  in
  let assert_graphql_error label variables_json =
    let resp = exec_ok ~config ~allow_mutations:false ~variables_json query in
    Alcotest.(check bool) (label ^ " returns errors") true
      (List.length (resp |> member "errors" |> to_list) >= 1);
    Alcotest.(check bool) (label ^ " sets data to null") true
      (resp |> member "data" = `Null)
  in
  List.iter
    (fun (label, bad_since) ->
      assert_graphql_error label (`Assoc [ ("since", `String bad_since) ]))
    [ ("non-date since", "not-a-date")
    ; ("invalid Feb 30 since", "2026-02-30")
    ; ("non-leap Feb 29 since", "2026-02-29")
    ; ("slash-separated since", "2026/01/01")
    ];
  assert_graphql_error "month 13 until"
    (`Assoc [ ("until", `String "2026-13-01") ]);
  assert_graphql_error "reversed range"
    (`Assoc
       [ ("since", `String "2026-05-10")
       ; ("until", `String "2026-05-01")
       ]);
  let leap_resp =
    exec_ok ~config ~allow_mutations:false
      ~variables_json:
        (`Assoc
           [ ("since", `String "2024-02-29")
           ; ("until", `String "2024-02-29")
           ])
      query
  in
  Alcotest.(check bool) "leap day accepted without errors" true
    (member "errors" leap_resp = `Null);
  List.iter
    (fun (label, vars) ->
      let resp =
        exec_ok ~config ~allow_mutations:false ~variables_json:vars query
      in
      Alcotest.(check bool) (label ^ " accepted without errors") true
        (member "errors" resp = `Null);
      Alcotest.(check int) (label ^ " returns 0 verdicts") 0
        (resp |> member "data" |> member "harnessHealth" |> member "calibration"
       |> member "totalVerdicts" |> to_int))
    [ ("one-sided until before 2020-01-01", `Assoc [ ("until", `String "2019-12-31") ])
    ; ("one-sided since after 2099-12-31", `Assoc [ ("since", `String "2100-01-01") ])
    ];
  let module Review = Masc.Task.Anti_rationalization in
  let record_sample task_id notes =
    let req : Review.review_request =
      {
        task_title = "title-" ^ task_id;
        task_description = "desc";
        task_id;
        completion_notes = notes;
        agent_name = "producer-a";
        evidence_refs = [];
        evidence_images = [];
      }
    in
    let result : Review.review_result =
      {
        verdict = Some (Review.Approve "ok");
        evaluator_runtime = "judge-rt";
        generator_runtime = Some "prod-rt";
        evaluator_execution = None;
        gate = Review.Structured_tool;
        fallback_reason = None;
        retryable_runtimes = [];
        model_absent_runtimes = [];
      }
    in
    Masc.Eval_calibration.record_verdict ~base_path ~task_id ~req ~result ();
    req
  in
  let req1 = record_sample "task-hh-c1" "notes-c1" in
  ignore (record_sample "task-hh-c2" "notes-c2");
  let read_counts ?variables_json () =
    let resp =
      exec_ok ~config ~allow_mutations:false ?variables_json query
    in
    Alcotest.(check bool) "no errors" true (member "errors" resp = `Null);
    let cal =
      resp |> member "data" |> member "harnessHealth" |> member "calibration"
    in
    (cal |> member "totalVerdicts" |> to_int, cal |> member "labeledCount" |> to_int)
  in
  Alcotest.(check (pair int int)) "initial unbounded read populates cache" (2, 0)
    (read_counts ());
  ignore (record_sample "task-hh-c3" "notes-c3");
  Alcotest.(check (pair int int)) "cache hit serves previous count without invalidation"
    (2, 0)
    (read_counts ());
  Alcotest.(check (pair int int)) "empty string bounds share unbounded cache key"
    (2, 0)
    (read_counts
       ~variables_json:
         (`Assoc [ ("since", `String ""); ("until", `String "") ])
       ());
  Alcotest.(check (pair int int)) "distinct window does not collide with unbounded key"
    (0, 0)
    (read_counts
       ~variables_json:
         (`Assoc
            [ ("since", `String "2020-01-01")
            ; ("until", `String "2020-01-02")
            ])
       ());
  Graphql_api.invalidate_harness_health_cache ~base_path ();
  Alcotest.(check (pair int int)) "explicit invalidation refreshes count" (3, 0)
    (read_counts ());
  Fun.protect
    ~finally:(fun () ->
      Masc.Eval_calibration.install_written_observer (fun ~base_path:_ -> ()))
    (fun () ->
      Masc.Eval_calibration.install_written_observer (fun ~base_path:seen ->
        Graphql_api.invalidate_harness_health_cache ~base_path:seen ());
      ignore (record_sample "task-hh-c4" "notes-c4");
      Alcotest.(check (pair int int)) "written observer invalidates on record_verdict"
        (4, 0)
        (read_counts ());
      let hash1 =
        Masc.Eval_calibration.notes_hash ~task_title:req1.task_title
          ~notes:req1.completion_notes
      in
      Masc.Eval_calibration.record_human_label ~base_path ~notes_hash:hash1
        ~human_verdict:Masc.Eval_calibration.Approve_label ~labeler:"op-1"
        ~reason:"confirmed";
      Alcotest.(check (pair int int)) "written observer invalidates on record_human_label"
        (4, 1)
        (read_counts ()))

let test_harness_health_cache_bounded_eviction () =
  with_workspace @@ fun ~base_path ~config ->
  Graphql_api.invalidate_harness_health_cache ();
  let open Yojson.Safe.Util in
  let query =
    {|query HarnessHealthCacheBound($since: String, $until: String) {
        harnessHealth(since: $since, until: $until) {
          generatedAt
          calibration {
            totalVerdicts
          }
        }
      }|}
  in
  let module Review = Masc.Task.Anti_rationalization in
  let record_sample task_id notes =
    let req : Review.review_request =
      {
        task_title = "title-" ^ task_id;
        task_description = "desc";
        task_id;
        completion_notes = notes;
        agent_name = "producer-a";
        evidence_refs = [];
        evidence_images = [];
      }
    in
    let result : Review.review_result =
      {
        verdict = Some (Review.Approve "ok");
        evaluator_runtime = "judge-rt";
        generator_runtime = Some "prod-rt";
        evaluator_execution = None;
        gate = Review.Structured_tool;
        fallback_reason = None;
        retryable_runtimes = [];
        model_absent_runtimes = [];
      }
    in
    Masc.Eval_calibration.record_verdict ~base_path ~task_id ~req ~result ()
  in
  record_sample "task-hh-b1" "notes-b1";
  record_sample "task-hh-b2" "notes-b2";
  let read_window ?variables_json () =
    let resp =
      exec_ok ~config ~allow_mutations:false ?variables_json query
    in
    Alcotest.(check bool) "no errors" true (member "errors" resp = `Null);
    let hh = resp |> member "data" |> member "harnessHealth" in
    ( hh |> member "generatedAt" |> to_float
    , hh |> member "calibration" |> member "totalVerdicts" |> to_int )
  in
  let wide_vars =
    `Assoc
      [ ("since", `String "2020-01-01")
      ; ("until", `String "2099-12-31")
      ]
  in
  (* Query unbounded (None, None) first: earliest timestamp and smallest key
     under Option.compare (None < Some _), so eviction is deterministic even
     when hh_cached_at floats tie inside a tight loop. *)
  let _, initial_unbounded = read_window () in
  Alcotest.(check int) "initial unbounded count" 2 initial_unbounded;
  (* 63 distinct valid single-day windows in non-leap year 2025:
     Jan (31) + Feb (28) + Mar 1..4 (4) = 63. *)
  let past_dates =
    List.concat
      [ List.init 31 (fun i -> Printf.sprintf "2025-01-%02d" (i + 1))
      ; List.init 28 (fun i -> Printf.sprintf "2025-02-%02d" (i + 1))
      ; List.init 4 (fun i -> Printf.sprintf "2025-03-%02d" (i + 1))
      ]
  in
  Alcotest.(check int) "63 distinct past dates" 63 (List.length past_dates);
  List.iter
    (fun day ->
      let vars = `Assoc [ ("since", `String day); ("until", `String day) ] in
      let _, count = read_window ~variables_json:vars () in
      Alcotest.(check int) ("past day " ^ day ^ " count") 0 count)
    past_dates;
  (* 64th distinct bounded window (65th total insert) evicts (None, None)
     while retaining the newly inserted wide window at totalVerdicts = 2. *)
  let wide_gen_at, initial_wide = read_window ~variables_json:wide_vars () in
  Alcotest.(check int) "initial wide window count" 2 initial_wide;
  record_sample "task-hh-b3" "notes-b3";
  let cached_wide_gen_at, cached_wide =
    read_window ~variables_json:wide_vars ()
  in
  Alcotest.(check int) "wide window remains cached after eviction" 2 cached_wide;
  Alcotest.(check (float 0.0)) "wide window preserves generatedAt"
    wide_gen_at cached_wide_gen_at;
  let _, refreshed_unbounded = read_window () in
  Alcotest.(check int) "evicted unbounded key recomputes with new verdict" 3
    refreshed_unbounded

let test_keeper_groups_ssot_and_cache_ready_states () =
  let state_label = function
    | Graphql_api.Cache_fresh -> "fresh"
    | Graphql_api.Cache_stale -> "stale"
    | Graphql_api.Cache_expired -> "expired"
  in
  Alcotest.(check (list string))
    "Cache_stats_types enumerates all three ready states transparently"
    [ "fresh"; "stale"; "expired" ]
    (List.map state_label Masc.Cache_stats_types.all_of_cache_ready_state);
  let pairs_of groups =
    List.map
      (fun (g : Masc.Keeper_types_profile.keeper_group) ->
        (g.group_name, g.keepers))
      groups
  in
  Alcotest.(check (list (pair (option string) (list string))))
    "empty keeper list yields empty groups" []
    (pairs_of (Masc.Keeper_types_profile.group_keepers []));
  let grouped =
    Masc.Keeper_types_profile.group_keepers
      [ ("zoe", None)
      ; ("bob", Some "  beta ")
      ; ("amy", Some "")
      ; ("dan", Some "alpha")
      ; ("cal", Some "alpha")
      ; ("cal", Some "  alpha  ")
      ]
  in
  Alcotest.(check (list (pair (option string) (list string))))
    "named groups sort ascending, None last, members sorted with duplicates kept"
    [ (Some "alpha", [ "cal"; "cal"; "dan" ])
    ; (Some "beta", [ "bob" ])
    ; (None, [ "amy"; "zoe" ])
    ]
    (pairs_of grouped)

let make_test_task ?(description = "") ?(priority = 2) ?contract ?handoff_context
    ~id ~title ~created_at task_status : Masc_domain.task =
  {
    id;
    title;
    description;
    task_status;
    priority;
    files = [];
    created_at;
    created_by = None;
    predecessor_task_id = None;
    contract;
    execution_links = Masc_domain.no_execution_links;
    handoff_context;
    cycle_count = 0;
    flaw_rejections = [];
  }

let write_test_tasks config (tasks : Masc_domain.task list) =
  let current = Workspace_backlog.read_backlog config in
  Workspace_backlog.write_backlog config { current with tasks }

let test_tasks_query_all_lifecycles_and_unavailable () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Tasks pass"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
         ~id:"goal-tasks-1" ~title:"Tasks Goal" ~measure
         ~procedure:"Verify tasks" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let contract : Masc_domain.task_contract =
    {
      completion_contract = [ "all tests pass" ];
      required_evidence = [ "ci-log" ];
      inspect_gate_evidence = [ "diff-review" ];
      verify_gate_evidence = [ "typecheck" ];
    }
  in
  let decoded_handoff : Masc_domain.task_handoff_context =
    {
      summary = "handed off to verifier";
      reason = Some "blocked on review";
      next_step = Some "run checks";
      failure_mode = Some "ci_timeout";
      evidence_refs = [ "note:pr-1"; "artifact:build.log" ];
      updated_at = Some "2026-01-01T00:01:15Z";
      updated_by = Some "keeper-a";
    }
  in
  let corrupt_handoff_json = `String "corrupt-handoff" in
  let expected_unreadable_reason =
    match Masc_domain.stored_handoff_context_of_yojson corrupt_handoff_json with
    | Masc_domain.Handoff_unreadable { reason; _ } -> reason
    | Masc_domain.Handoff_decoded _ ->
        Alcotest.fail "expected corrupt string handoff to decode as unreadable"
  in
  let tasks =
    [ make_test_task ~id:"t-todo" ~title:"Todo task" ~description:"d0"
        ~priority:1 ~created_at:"2026-01-01T00:00:01Z" ~contract
        Masc_domain.Todo
    ; make_test_task ~id:"t-claimed" ~title:"Claimed task"
        ~created_at:"2026-01-01T00:00:02Z"
        ~handoff_context:(Masc_domain.Handoff_decoded decoded_handoff)
        (Masc_domain.Claimed
           { assignee = "keeper-a"; claimed_at = "2026-01-01T00:01:00Z" })
    ; make_test_task ~id:"t-inprog" ~title:"InProgress task"
        ~created_at:"2026-01-01T00:00:03Z"
        ~handoff_context:
          (Masc_domain.Handoff_unreadable
             { raw = corrupt_handoff_json; reason = expected_unreadable_reason })
        (Masc_domain.InProgress
           { assignee = "keeper-b"; started_at = "2026-01-01T00:02:00Z" })
    ; make_test_task ~id:"t-await" ~title:"Awaiting task"
        ~created_at:"2026-01-01T00:00:04Z"
        (Masc_domain.AwaitingVerification
           {
             assignee = "keeper-c";
             started_at = "2026-01-01T00:03:00Z";
             submitted_at = "2026-01-01T00:04:00Z";
             verification_id = "vr-task-await";
           })
    ; make_test_task ~id:"t-done" ~title:"Done task"
        ~created_at:"2026-01-01T00:00:05Z"
        (Masc_domain.Done
           {
             assignee = "keeper-d";
             completed_at = "2026-01-01T00:05:00Z";
             notes = Some "shipped";
           })
    ; make_test_task ~id:"t-cancel" ~title:"Cancelled task"
        ~created_at:"2026-01-01T00:00:06Z"
        (Masc_domain.Cancelled
           {
             cancelled_by = "operator";
             cancelled_at = "2026-01-01T00:06:00Z";
             reason = Some "superseded";
           })
    ]
  in
  let mk_rejection ~task_id ~committed_at :
      Masc_domain.pending_completion_rejection =
    {
      task_id;
      verification_id = "vrf-" ^ task_id;
      producer = "keeper-p";
      reason = "needs evidence";
      authority = Masc_domain.Human_operator { operator_id = "op-test" };
      committed_at;
    }
  in
  let current_backlog = Workspace_backlog.read_backlog config in
  Workspace_backlog.write_backlog config
    {
      current_backlog with
      tasks;
      pending_completion_rejections =
        [ mk_rejection ~task_id:"t-claimed" ~committed_at:"2026-01-01T00:01:30Z" ];
      delivered_completion_rejections =
        [ mk_rejection ~task_id:"t-inprog" ~committed_at:"2026-01-01T00:02:45Z" ];
    };
  ok_or_fail "link task to goal"
    (Workspace_goal_index.link_task_to_goal_result config
       ~goal_id:"goal-tasks-1" ~task_id:"t-todo");
  let query =
    {|{
        tasks {
          __typename
          ... on TasksSnapshot {
            generatedAt
            backlog { todo claimed inProgress awaitingVerification done cancelled }
            currentTasks { taskId }
            tasksConnection(first: 100) {
              edges {
                node {
              id
              taskId
              title
              description
              priority
              createdAt
              lastTransitionAt
              goalId
              contract {
                completionContract
                requiredEvidence
                inspectGateEvidence
                verifyGateEvidence
              }
              lifecycle {
                __typename
                ... on TaskTodo { todo }
                ... on TaskClaimed { assignee { name } assigneeName claimedAt }
                ... on TaskInProgress { assignee { name } assigneeName startedAt }
                ... on TaskAwaitingVerification {
                  assignee { name } assigneeName startedAt submittedAt verificationId
                }
                ... on TaskDone { assignee { name } assigneeName completedAt notes }
                ... on TaskCancelled { cancelledBy cancelledAt reason }
              }
              unansweredRejection {
                committedAt
                delivery
              }
              handoff {
                __typename
                ... on TaskHandoffDecoded {
                  summary
                  reason
                  nextStep
                  failureMode
                  evidenceRefs
                  updatedAt
                  updatedBy
                }
                ... on TaskHandoffUnreadable {
                  detail
                }
              }
                }
              }
            }
          }
          ... on TasksBacklogUnavailable { detail }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let snap = exec_ok ~config query |> member "data" |> member "tasks" in
  Alcotest.(check string) "typename" "TasksSnapshot"
    (snap |> member "__typename" |> to_string);
  let backlog = snap |> member "backlog" in
  Alcotest.(check int) "todo count" 1 (backlog |> member "todo" |> to_int);
  Alcotest.(check int) "claimed count" 1 (backlog |> member "claimed" |> to_int);
  Alcotest.(check int) "inProgress count" 1
    (backlog |> member "inProgress" |> to_int);
  Alcotest.(check int) "awaitingVerification count" 1
    (backlog |> member "awaitingVerification" |> to_int);
  Alcotest.(check int) "done count" 1 (backlog |> member "done" |> to_int);
  Alcotest.(check int) "cancelled count" 1
    (backlog |> member "cancelled" |> to_int);
  let rows =
    snap |> member "tasksConnection" |> member "edges" |> to_list
    |> List.map (fun e -> member "node" e)
  in
  Alcotest.(check int) "6 tasks returned" 6 (List.length rows);
  Alcotest.(check (list string))
    "currentTasks leaves out the two that ended long ago"
    [ "t-todo"; "t-claimed"; "t-inprog"; "t-await" ]
    (snap |> member "currentTasks" |> to_list
     |> List.map (fun r -> r |> member "taskId" |> to_string));
  let find_row tid =
    List.find (fun r -> r |> member "taskId" |> to_string = tid) rows
  in
  let r_todo = find_row "t-todo" in
  Alcotest.(check string) "t-todo global id"
    Graphql_node_ref.(encode (Task "t-todo"))
    (r_todo |> member "id" |> to_string);
  Alcotest.(check (option string)) "t-todo goalId" (Some "goal-tasks-1")
    (r_todo |> member "goalId" |> to_string_option);
  Alcotest.(check (list string)) "t-todo completionContract"
    [ "all tests pass" ]
    (r_todo |> member "contract" |> member "completionContract" |> to_list
     |> List.map to_string);
  Alcotest.(check string) "t-todo lifecycle" "TaskTodo"
    (r_todo |> member "lifecycle" |> member "__typename" |> to_string);
  Alcotest.(check bool) "t-todo flag" true
    (r_todo |> member "lifecycle" |> member "todo" |> to_bool);
  let r_claimed = find_row "t-claimed" in
  Alcotest.(check (option string)) "t-claimed goalId" None
    (r_claimed |> member "goalId" |> to_string_option);
  Alcotest.(check string) "t-claimed lifecycle" "TaskClaimed"
    (r_claimed |> member "lifecycle" |> member "__typename" |> to_string);
  (* This workspace has no Keeper, so the names stay and the edges are null.
     test_graphql_keepers reads the edges to real Keepers. *)
  List.iter
    (fun (tid, holder) ->
      let lifecycle = find_row tid |> member "lifecycle" in
      Alcotest.(check string) (tid ^ " assigneeName") holder
        (lifecycle |> member "assigneeName" |> to_string);
      Alcotest.(check bool) (tid ^ " assignee is no Keeper") true
        (lifecycle |> member "assignee" = `Null))
    [ ("t-claimed", "keeper-a"); ("t-inprog", "keeper-b"); ("t-await", "keeper-c")
    ; ("t-done", "keeper-d") ];
  let r_inprog = find_row "t-inprog" in
  Alcotest.(check string) "t-inprog lifecycle" "TaskInProgress"
    (r_inprog |> member "lifecycle" |> member "__typename" |> to_string);
  let r_await = find_row "t-await" in
  Alcotest.(check string) "t-await lifecycle" "TaskAwaitingVerification"
    (r_await |> member "lifecycle" |> member "__typename" |> to_string);
  Alcotest.(check string) "t-await verificationId" "vr-task-await"
    (r_await |> member "lifecycle" |> member "verificationId" |> to_string);
  let r_done = find_row "t-done" in
  Alcotest.(check string) "t-done lifecycle" "TaskDone"
    (r_done |> member "lifecycle" |> member "__typename" |> to_string);
  Alcotest.(check (option string)) "t-done notes" (Some "shipped")
    (r_done |> member "lifecycle" |> member "notes" |> to_string_option);
  let r_cancel = find_row "t-cancel" in
  Alcotest.(check string) "t-cancel lifecycle" "TaskCancelled"
    (r_cancel |> member "lifecycle" |> member "__typename" |> to_string);
  Alcotest.(check (option string)) "t-cancel reason" (Some "superseded")
    (r_cancel |> member "lifecycle" |> member "reason" |> to_string_option);
  Alcotest.(check bool) "t-todo unansweredRejection is null" true
    (r_todo |> member "unansweredRejection" = `Null);
  let r_claim_rej = find_row "t-claimed" |> member "unansweredRejection" in
  Alcotest.(check string) "t-claimed rejection committedAt"
    "2026-01-01T00:01:30Z" (r_claim_rej |> member "committedAt" |> to_string);
  Alcotest.(check string) "t-claimed rejection delivery"
    "AWAITING_DELIVERY" (r_claim_rej |> member "delivery" |> to_string);
  let r_prog_rej = find_row "t-inprog" |> member "unansweredRejection" in
  Alcotest.(check string) "t-inprog rejection committedAt"
    "2026-01-01T00:02:45Z" (r_prog_rej |> member "committedAt" |> to_string);
  Alcotest.(check string) "t-inprog rejection delivery"
    "DELIVERED" (r_prog_rej |> member "delivery" |> to_string);
  Alcotest.(check bool) "t-todo handoff is null" true
    (r_todo |> member "handoff" = `Null);
  let r_claim_handoff = r_claimed |> member "handoff" in
  Alcotest.(check string) "t-claimed handoff typename" "TaskHandoffDecoded"
    (r_claim_handoff |> member "__typename" |> to_string);
  Alcotest.(check string) "t-claimed handoff summary" "handed off to verifier"
    (r_claim_handoff |> member "summary" |> to_string);
  Alcotest.(check (option string)) "t-claimed handoff reason"
    (Some "blocked on review")
    (r_claim_handoff |> member "reason" |> to_string_option);
  Alcotest.(check (option string)) "t-claimed handoff nextStep"
    (Some "run checks")
    (r_claim_handoff |> member "nextStep" |> to_string_option);
  Alcotest.(check (option string)) "t-claimed handoff failureMode"
    (Some "ci_timeout")
    (r_claim_handoff |> member "failureMode" |> to_string_option);
  Alcotest.(check (list string)) "t-claimed handoff evidenceRefs"
    [ "note:pr-1"; "artifact:build.log" ]
    (r_claim_handoff |> member "evidenceRefs" |> to_list |> List.map to_string);
  Alcotest.(check (option string)) "t-claimed handoff updatedAt"
    (Some "2026-01-01T00:01:15Z")
    (r_claim_handoff |> member "updatedAt" |> to_string_option);
  Alcotest.(check (option string)) "t-claimed handoff updatedBy"
    (Some "keeper-a")
    (r_claim_handoff |> member "updatedBy" |> to_string_option);
  let r_prog_handoff = r_inprog |> member "handoff" in
  Alcotest.(check string) "t-inprog handoff typename" "TaskHandoffUnreadable"
    (r_prog_handoff |> member "__typename" |> to_string);
  Alcotest.(check string) "t-inprog handoff detail" expected_unreadable_reason
    (r_prog_handoff |> member "detail" |> to_string);
  (* Corrupt primary & recovery backlog -> TasksBacklogUnavailable *)
  let recovery_path = Workspace_backlog.backlog_recovery_path config in
  if Sys.file_exists recovery_path then Unix.unlink recovery_path;
  write_raw (Workspace_backlog.backlog_path config) "{corrupt-backlog";
  Workspace_backlog.invalidate_backlog_cache config;
  let unavailable = exec_ok ~config query |> member "data" |> member "tasks" in
  Alcotest.(check string) "unavailable typename" "TasksBacklogUnavailable"
    (unavailable |> member "__typename" |> to_string);
  Alcotest.(check bool) "unavailable detail non-empty" true
    (String.length (unavailable |> member "detail" |> to_string) > 0)

(* A Task's flaw rejections read as the chain stored them: oldest first, each
   with its authority, its flaws in the order named, and its progress. A
   rejection that did not shrink names the baseline's flaws. A Task with no
   such rejection has an empty list. *)
let test_task_flaw_rejections_read_as_stored () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let authority = Masc_domain.System_llm_agent { agent_run_id = "judge-1" } in
  let flaws ids =
    ok_or_fail "flaws"
      (Rejection_flaws.of_list
         (List.map
            (fun id -> { Rejection_flaws.id; description = "fix " ^ id })
            ids)
      |> Result.map_error Rejection_flaws.refusal_to_string)
  in
  let row verification_id ids progress rejected_at : Masc_domain.Flaw_rejection.t =
    { verification_id; authority; flaws = flaws ids; progress; rejected_at }
  in
  let rows =
    [ row "vrf-1" [ "alt-text"; "contrast" ] Masc_domain.Flaw_rejection.First
        "2026-12-17T01:00:00Z";
      row "vrf-2" [ "alt-text" ] Masc_domain.Flaw_rejection.Shrunk
        "2026-12-17T02:00:00Z";
      row "vrf-3" [ "alt-text"; "focus-order" ]
        (Masc_domain.Flaw_rejection.Not_shrinking { previous = flaws [ "alt-text" ] })
        "2026-12-17T03:00:00Z" ]
  in
  let in_progress =
    Masc_domain.InProgress
      { assignee = "keeper-p"; started_at = "2026-12-17T00:00:00Z" }
  in
  write_test_tasks config
    [ { (make_test_task ~id:"t-flaws" ~title:"Rejected thrice"
           ~created_at:"2026-12-17T00:00:00Z" in_progress)
        with flaw_rejections = rows };
      make_test_task ~id:"t-clean" ~title:"Never rejected"
        ~created_at:"2026-12-17T00:00:01Z" in_progress ];
  let query =
    {|{
        tasks {
          ... on TasksSnapshot {
            currentTasks {
              taskId
              flawRejections {
                verificationId
                authorityKind
                authorityActor
                flaws { flawId description }
                progress {
                  __typename
                  ... on TaskFlawProgressFirst { first }
                  ... on TaskFlawProgressShrunk { shrunk }
                  ... on TaskFlawProgressNotShrinking { previous { flawId } }
                }
                rejectedAt
              }
            }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let tasks =
    exec_ok ~config query |> member "data" |> member "tasks"
    |> member "currentTasks" |> to_list
  in
  let rejections task_id =
    match
      List.find_opt
        (fun row -> String.equal (row |> member "taskId" |> to_string) task_id)
        tasks
    with
    | Some row -> row |> member "flawRejections" |> to_list
    | None -> Alcotest.failf "no row for %s" task_id
  in
  let ids json = json |> to_list |> List.map (fun f -> f |> member "flawId" |> to_string) in
  let rows = rejections "t-flaws" in
  Alcotest.(check (list string)) "oldest first"
    [ "vrf-1"; "vrf-2"; "vrf-3" ]
    (List.map (fun row -> row |> member "verificationId" |> to_string) rows);
  Alcotest.(check (list string)) "the progress of each"
    [ "TaskFlawProgressFirst"; "TaskFlawProgressShrunk";
      "TaskFlawProgressNotShrinking" ]
    (List.map
       (fun row -> row |> member "progress" |> member "__typename" |> to_string)
       rows);
  (match rows with
   | [ first; _; stopped ] ->
       Alcotest.(check (list string)) "the flaws in the order named"
         [ "alt-text"; "contrast" ] (first |> member "flaws" |> ids);
       Alcotest.(check string) "a flaw's description" "fix contrast"
         (first |> member "flaws" |> to_list |> List.rev |> List.hd
          |> member "description" |> to_string);
       Alcotest.(check string) "the authority's kind" "SYSTEM_LLM_AGENT"
         (first |> member "authorityKind" |> to_string);
       Alcotest.(check string) "the authority's actor" "judge-1"
         (first |> member "authorityActor" |> to_string);
       Alcotest.(check string) "the time it was committed"
         "2026-12-17T01:00:00Z" (first |> member "rejectedAt" |> to_string);
       Alcotest.(check (list string)) "the baseline it did not shrink from"
         [ "alt-text" ] (stopped |> member "progress" |> member "previous" |> ids)
   | _ -> Alcotest.fail "three rejections");
  Alcotest.(check int) "a Task never rejected with flaws has none" 0
    (List.length (rejections "t-clean"))

let test_tasks_connection_keyset_prepend_eviction_and_bad_cursor () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let t1 =
    make_test_task ~id:"task-1" ~title:"One" ~created_at:"2026-01-01T00:00:01Z"
      Masc_domain.Todo
  in
  let t2 =
    make_test_task ~id:"task-2" ~title:"Two" ~created_at:"2026-01-01T00:00:02Z"
      Masc_domain.Todo
  in
  let t3 =
    make_test_task ~id:"task-3" ~title:"Three"
      ~created_at:"2026-01-01T00:00:03Z" Masc_domain.Todo
  in
  let t4 =
    make_test_task ~id:"task-4" ~title:"Four" ~created_at:"2026-01-01T00:00:04Z"
      Masc_domain.Todo
  in
  write_test_tasks config [ t1; t2; t3 ];
  let open Yojson.Safe.Util in
  let run_page ?after first =
    let after_arg =
      match after with
      | None -> ""
      | Some c -> Printf.sprintf ", after: %S" c
    in
    let q =
      Printf.sprintf
        {|{
            tasks {
              ... on TasksSnapshot {
                tasksConnection(first: %d%s) {
                  totalCount
                  pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
                  edges { cursor node { taskId } }
                }
              }
            }
          }|}
        first after_arg
    in
    exec_ok ~config q
  in
  let p1 = run_page 1 |> member "data" |> member "tasks" |> member "tasksConnection" in
  Alcotest.(check int) "totalCount 3" 3 (p1 |> member "totalCount" |> to_int);
  Alcotest.(check bool) "hasNextPage true" true
    (p1 |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  let p1_ids =
    p1 |> member "edges" |> to_list
    |> List.map (fun e -> e |> member "node" |> member "taskId" |> to_string)
  in
  Alcotest.(check (list string)) "newest first page 1" [ "task-3" ] p1_ids;
  let c3 = p1 |> member "pageInfo" |> member "endCursor" |> to_string in
  (* Prepend newer task-4; after=c3 must continue at [task-2; task-1] without duplicating task-3. *)
  write_test_tasks config [ t1; t2; t3; t4 ];
  let p2 =
    run_page ~after:c3 2 |> member "data" |> member "tasks"
    |> member "tasksConnection"
  in
  let p2_ids =
    p2 |> member "edges" |> to_list
    |> List.map (fun e -> e |> member "node" |> member "taskId" |> to_string)
  in
  Alcotest.(check (list string)) "prepend stable page 2" [ "task-2"; "task-1" ]
    p2_ids;
  (* Evict anchor task-3; keyset fallback still continues at [task-2; task-1]. *)
  write_test_tasks config [ t1; t2; t4 ];
  let p3 =
    run_page ~after:c3 2 |> member "data" |> member "tasks"
    |> member "tasksConnection"
  in
  let p3_ids =
    p3 |> member "edges" |> to_list
    |> List.map (fun e -> e |> member "node" |> member "taskId" |> to_string)
  in
  Alcotest.(check (list string)) "eviction fallback" [ "task-2"; "task-1" ]
    p3_ids;
  (* Malformed cursor is rejected. *)
  let bad = run_page ~after:"not-a-cursor" 2 in
  Alcotest.(check bool) "malformed cursor returns error" true
    (List.length (bad |> member "errors" |> to_list) >= 1)

let test_node_resolves_task_verification_run_keeper_group_and_auth () =
  with_workspace @@ fun ~base_path ~config ->
  let t1 =
    make_test_task ~id:"node-task-1" ~title:"Node Task"
      ~created_at:"2026-01-01T00:00:01Z" Masc_domain.Todo
  in
  write_test_tasks config [ t1 ];
  (* A finished Task the archive pass moved out of the backlog. *)
  let archived =
    make_test_task ~id:"node-task-archived" ~title:"Archived Task"
      ~created_at:"2026-01-01T00:00:00Z"
      (Masc_domain.Done
         { assignee = "worker"; completed_at = "2026-01-02T00:00:00Z"; notes = None })
  in
  (* An archive row that still names a backlog Task: the backlog copy answers. *)
  let archived_copy =
    make_test_task ~id:"node-task-1" ~title:"Archived copy"
      ~created_at:"2026-01-01T00:00:01Z"
      (Masc_domain.Done
         { assignee = "worker"; completed_at = "2026-01-02T00:00:00Z"; notes = None })
  in
  ok_or_fail "archive a task"
    (Workspace_task_id.append_archive_tasks config [ archived; archived_copy ]);
  let module Vrr = Masc.Verification_run_registry in
  let reg = Vrr.global () in
  Vrr.register_running reg ~verification_id:"node-vr-1" ~task_id:"node-task-1"
    ~producer:"keeper-a" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-1" ~started_at:1700000100.0;
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  write_raw (Filename.concat keepers_dir "k-alpha.toml")
    "[keeper]\nname = \"k-alpha\"\ngroup = \"alpha\"\n";
  write_raw (Filename.concat keepers_dir "k-lit.toml")
    "[keeper]\nname = \"k-lit\"\ngroup = \"ungrouped\"\n";
  write_raw (Filename.concat keepers_dir "k-none.toml")
    "[keeper]\nname = \"k-none\"\n";
  let tid = Graphql_node_ref.(encode (Task "node-task-1")) in
  let archived_tid =
    Graphql_node_ref.(encode (Task "node-task-archived"))
  in
  let vrid =
    Graphql_node_ref.(encode (Verification_run "node-vr-1"))
  in
  let kg_alpha = Graphql_node_ref.(encode (Keeper_group (Keeper_group_ref.Named "alpha"))) in
  let kg_lit = Graphql_node_ref.(encode (Keeper_group (Keeper_group_ref.Named "ungrouped"))) in
  let kg_none = Graphql_node_ref.(encode (Keeper_group Keeper_group_ref.Ungrouped)) in
  let missing_t =
    Graphql_node_ref.(encode (Task "no-such-task"))
  in
  let missing_vr =
    Graphql_node_ref.(encode (Verification_run "no-such-vr"))
  in
  let missing_kg =
    Graphql_node_ref.(encode (Keeper_group (Keeper_group_ref.Named "no-such-group")))
  in
  let query =
    Printf.sprintf
      {|{
          task: node(id: %S) {
            __typename id
            ... on Task { taskId title }
          }
          vr: node(id: %S) {
            __typename id
            ... on VerificationRun { verificationId taskId }
          }
          kgAlpha: node(id: %S) {
            __typename id
            ... on KeeperGroup { name keepers }
          }
          kgLit: node(id: %S) {
            __typename id
            ... on KeeperGroup { name keepers }
          }
          kgNone: node(id: %S) {
            __typename id
            ... on KeeperGroup { name keepers }
          }
          missingTask: node(id: %S) { id }
          missingVr: node(id: %S) { id }
          missingKg: node(id: %S) { id }
          archivedTask: node(id: %S) { id ... on Task { taskId } }
        }|}
      tid vrid kg_alpha kg_lit kg_none missing_t missing_vr missing_kg
      archived_tid
  in
  let open Yojson.Safe.Util in
  let response = exec_ok ~config query in
  Alcotest.(check string) "the nodes answer without errors" "null"
    (Yojson.Safe.to_string (response |> member "errors"));
  let data = response |> member "data" in
  Alcotest.(check string) "task node typename" "Task"
    (data |> member "task" |> member "__typename" |> to_string);
  Alcotest.(check string) "task node taskId" "node-task-1"
    (data |> member "task" |> member "taskId" |> to_string);
  Alcotest.(check string) "the backlog copy answers, not the archived one" "Node Task"
    (data |> member "task" |> member "title" |> to_string);
  Alcotest.(check string) "vr node typename" "VerificationRun"
    (data |> member "vr" |> member "__typename" |> to_string);
  Alcotest.(check string) "vr node verificationId" "node-vr-1"
    (data |> member "vr" |> member "verificationId" |> to_string);
  Alcotest.(check (option string)) "kgAlpha name" (Some "alpha")
    (data |> member "kgAlpha" |> member "name" |> to_string_option);
  Alcotest.(check (list string)) "kgAlpha keepers" [ "k-alpha" ]
    (data |> member "kgAlpha" |> member "keepers" |> to_list
     |> List.map to_string);
  Alcotest.(check (option string)) "kgLit name" (Some "ungrouped")
    (data |> member "kgLit" |> member "name" |> to_string_option);
  Alcotest.(check (list string)) "kgLit keepers" [ "k-lit" ]
    (data |> member "kgLit" |> member "keepers" |> to_list
     |> List.map to_string);
  Alcotest.(check (option string)) "kgNone name" None
    (data |> member "kgNone" |> member "name" |> to_string_option);
  Alcotest.(check (list string)) "kgNone keepers" [ "k-none" ]
    (data |> member "kgNone" |> member "keepers" |> to_list
     |> List.map to_string);
  Alcotest.(check bool) "missingTask is null" true
    (data |> member "missingTask" = `Null);
  Alcotest.(check (option string)) "an archived task answers to its own id"
    (Some archived_tid)
    (data |> member "archivedTask" |> member "id" |> to_string_option);
  Alcotest.(check (option string)) "archived task taskId" (Some "node-task-archived")
    (data |> member "archivedTask" |> member "taskId" |> to_string_option);
  Alcotest.(check bool) "missingVr is null" true
    (data |> member "missingVr" = `Null);
  Alcotest.(check bool) "missingKg is null" true
    (data |> member "missingKg" = `Null);
  (* Narrowed caller without CanReadState is denied Query.tasks and Task node. *)
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-narrow-w11")
  in
  let narrowed_caller =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "narrow-w11";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ];
           })
      ()
  in
  let denied_tasks =
    exec_ok ~config ~caller:narrowed_caller "{ tasks { __typename } }"
  in
  Alcotest.(check bool) "narrowed caller denied Query.tasks" true
    (List.length (denied_tasks |> member "errors" |> to_list) >= 1);
  let denied_task_node =
    exec_ok ~config ~caller:narrowed_caller
      (Printf.sprintf "{ node(id: %S) { id } }" tid)
  in
  Alcotest.(check bool) "narrowed caller denied Task node" true
    (List.length (denied_task_node |> member "errors" |> to_list) >= 1);
  (* An archive that cannot be read: a Task the backlog does not hold is not
     known to be absent, so its node is null with the reason in errors. A
     backlog Task answers without reading the archive. *)
  write_raw (Workspace_utils_paths_backend.archive_path config) "{not json";
  let unreadable =
    exec_ok ~config
      (Printf.sprintf "{ task: node(id: %S) { id } missingTask: node(id: %S) { id } }"
         tid missing_t)
  in
  Alcotest.(check (option string)) "a backlog Task still answers" (Some tid)
    (unreadable |> member "data" |> member "task" |> member "id" |> to_string_option);
  Alcotest.(check bool) "a Task the backlog lacks is null" true
    (unreadable |> member "data" |> member "missingTask" = `Null);
  Alcotest.(check int) "with one error" 1
    (List.length (unreadable |> member "errors" |> to_list))

let test_cross_entity_edges_and_per_request_memoization () =
  with_workspace @@ fun ~base_path ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Entity graph OK"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
         ~id:"eg-goal-1" ~title:"Entity Graph Goal" ~measure
         ~procedure:"Traverse edges" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let t1 =
    make_test_task ~id:"eg-task-1" ~title:"Awaiting task 1"
      ~created_at:"2026-01-01T00:00:01Z"
      (Masc_domain.AwaitingVerification
         {
           assignee = "eg-keeper";
           started_at = "2026-01-01T00:01:00Z";
           submitted_at = "2026-01-01T00:02:00Z";
           verification_id = "eg-vr-1";
         })
  in
  let t2 =
    make_test_task ~id:"eg-task-2" ~title:"Awaiting task 2"
      ~created_at:"2026-01-01T00:00:02Z"
      (Masc_domain.AwaitingVerification
         {
           assignee = "eg-keeper";
           started_at = "2026-01-01T00:03:00Z";
           submitted_at = "2026-01-01T00:04:00Z";
           verification_id = "eg-vr-2";
         })
  in
  write_test_tasks config [ t1; t2 ];
  ok_or_fail "link eg-task-1"
    (Workspace_goal_index.link_task_to_goal_result config ~goal_id:"eg-goal-1"
       ~task_id:"eg-task-1");
  ok_or_fail "link eg-task-2"
    (Workspace_goal_index.link_task_to_goal_result config ~goal_id:"eg-goal-1"
       ~task_id:"eg-task-2");
  let module Vrr = Masc.Verification_run_registry in
  let vreg = Vrr.global () in
  Vrr.register_running vreg ~verification_id:"eg-vr-1" ~task_id:"eg-task-1"
    ~producer:"eg-keeper" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-1" ~started_at:1700001001.0;
  Vrr.register_running vreg ~verification_id:"eg-vr-2" ~task_id:"eg-task-2"
    ~producer:"eg-keeper" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-2" ~started_at:1700001002.0;
  let module Gvrr = Masc.Goal_verification_run_registry in
  let gvreg = Gvrr.global () in
  let criterion =
    Goal_store.Criterion
      {
        revision = "rev-eg";
        title = "Entity Graph Goal";
        measure;
        procedure = "Traverse edges";
      }
  in
  Gvrr.register_running gvreg ~run_id:"eg-gvr-1" ~goal_id:"eg-goal-1"
    ~request_id:"eg-req-1" ~criterion ~review_kind:Gvrr.Proof
    ~authority_actor:"goal-verifier" ~started_at:1700001003.0;
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  write_raw (Filename.concat keepers_dir "eg-keeper.toml")
    "[keeper]\nname = \"eg-keeper\"\ngroup = \"ops\"\n";
  let agents_dir = Workspace.agents_dir config in
  if not (Sys.file_exists agents_dir) then Unix.mkdir agents_dir 0o755;
  let eg_meta : Masc_domain.agent_meta =
    {
      session_id = "sess-eg";
      agent_type = "mcp";
      pid = None;
      hostname = None;
      tty = None;
      parent_task = None;
      keeper_name = Some "eg-keeper";
      keeper_id = Some "eg-kid-1";
    }
  in
  let eg_agent : Masc_domain.agent =
    {
      id = None;
      name = "eg-client";
      agent_type = "mcp";
      status = Masc_domain.Active;
      capabilities = [ "code" ];
      current_task = Some "eg-task-1";
      session_bound_at = "2026-01-01T00:00:00Z";
      last_seen = "2026-01-01T00:05:00Z";
      meta = Some eg_meta;
    }
  in
  write_raw
    (Filename.concat agents_dir "eg-client.json")
    (Yojson.Safe.to_string (Masc_domain.agent_to_yojson eg_agent));
  let ws_state = Workspace.read_state config in
  Workspace.write_state config
    { ws_state with Masc_domain.active_agents = [ "eg-plain-client" ] };
  let gid = Graphql_node_ref.(encode (Goal "eg-goal-1")) in
  let vr1_id =
    Graphql_node_ref.(encode (Verification_run "eg-vr-1"))
  in
  let vr2_id =
    Graphql_node_ref.(encode (Verification_run "eg-vr-2"))
  in
  let query =
    Printf.sprintf
      {|{
          goalNode: node(id: %S) {
            ... on Goal {
              id
              goalId
              tasks {
                id
                taskId
                goal { id goalId }
                lifecycle {
                  __typename
                  ... on TaskAwaitingVerification {
                    verificationId
                    verificationRun {
                      __typename
                      ... on VerificationRun { id verificationId }
                      ... on VerificationRunUnavailable { reason }
                    }
                  }
                }
              }
              tasksConnection(first: 1) {
                totalCount
                pageInfo { hasNextPage }
                edges { node { id taskId } }
              }
            }
          }
          vr1: node(id: %S) {
            ... on VerificationRun {
              id
              verificationId
              task {
                id
                taskId
                lifecycle {
                  __typename
                  ... on TaskAwaitingVerification {
                    verificationRun {
                      __typename
                      ... on VerificationRun { id verificationId }
                      ... on VerificationRunUnavailable { reason }
                    }
                  }
                }
              }
            }
          }
          vr2: node(id: %S) {
            ... on VerificationRun {
              id
              verificationId
              task { id taskId }
            }
          }
          goalVerificationRuns {
            rows {
              ... on GoalVerificationReviewRun {
                runId
                goal { id goalId }
              }
            }
          }
          mcpClients {
            clients {
              name
              keeperGroup { id name keepers }
            }
          }
        }|}
      gid vr1_id vr2_id
  in
  let load_counts : (string, int) Hashtbl.t = Hashtbl.create 8 in
  let resp =
    Graphql_api.For_testing.with_memo_load_observer
      (fun label ->
        let prev =
          match Hashtbl.find_opt load_counts label with
          | Some n -> n
          | None -> 0
        in
        Hashtbl.replace load_counts label (prev + 1))
      (fun () -> exec_ok ~config query)
  in
  let open Yojson.Safe.Util in
  let data = resp |> member "data" in
  (* Goal -> tasks -> goal + lifecycle.verificationRun *)
  let goal_node = data |> member "goalNode" in
  let goal_tasks = goal_node |> member "tasks" |> to_list in
  Alcotest.(check int) "goal has 2 canonical tasks" 2 (List.length goal_tasks);
  let gt1 =
    List.find (fun r -> r |> member "taskId" |> to_string = "eg-task-1")
      goal_tasks
  in
  Alcotest.(check string) "Goal.tasks[0].id matches Task global id"
    Graphql_node_ref.(encode (Task "eg-task-1"))
    (gt1 |> member "id" |> to_string);
  Alcotest.(check string) "Goal.tasks[0].goal.id round-trips to Goal global id"
    gid
    (gt1 |> member "goal" |> member "id" |> to_string);
  Alcotest.(check string) "TaskAwaitingVerification.verificationRun.id matches"
    vr1_id
    (gt1 |> member "lifecycle" |> member "verificationRun" |> member "id"
     |> to_string);
  (* Goal -> tasksConnection *)
  let conn = goal_node |> member "tasksConnection" in
  Alcotest.(check int) "Goal.tasksConnection totalCount" 2
    (conn |> member "totalCount" |> to_int);
  Alcotest.(check bool) "Goal.tasksConnection hasNextPage" true
    (conn |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  let conn_first_id =
    conn |> member "edges" |> to_list |> List.hd |> member "node"
    |> member "taskId" |> to_string
  in
  Alcotest.(check string) "Goal.tasksConnection newest-first" "eg-task-2"
    conn_first_id;
  (* VerificationRun -> task -> lifecycle -> verificationRun *)
  let vr1 = data |> member "vr1" in
  Alcotest.(check string) "VerificationRun.task.taskId" "eg-task-1"
    (vr1 |> member "task" |> member "taskId" |> to_string);
  Alcotest.(check string) "VerificationRun -> task -> verificationRun round-trip"
    vr1_id
    (vr1 |> member "task" |> member "lifecycle" |> member "verificationRun"
     |> member "id" |> to_string);
  (* GoalVerificationReviewRun -> goal *)
  let gvr_rows =
    data |> member "goalVerificationRuns" |> member "rows" |> to_list
  in
  let eg_gvr =
    List.find
      (fun r ->
        match r |> member "runId" |> to_string_option with
        | Some "eg-gvr-1" -> true
        | Some _ | None -> false)
      gvr_rows
  in
  Alcotest.(check string) "GoalVerificationReviewRun.goal.id" gid
    (eg_gvr |> member "goal" |> member "id" |> to_string);
  (* McpClient -> keeperGroup *)
  let clients = data |> member "mcpClients" |> member "clients" |> to_list in
  let eg_c =
    List.find (fun r -> r |> member "name" |> to_string = "eg-client") clients
  in
  Alcotest.(check string) "McpClient.keeperGroup.id"
    Graphql_node_ref.(encode (Keeper_group (Keeper_group_ref.Named "ops")))
    (eg_c |> member "keeperGroup" |> member "id" |> to_string);
  Alcotest.(check (option string)) "McpClient.keeperGroup.name" (Some "ops")
    (eg_c |> member "keeperGroup" |> member "name" |> to_string_option);
  let plain_c =
    List.find (fun r -> r |> member "name" |> to_string = "eg-plain-client")
      clients
  in
  Alcotest.(check bool) "non-keeper McpClient.keeperGroup is null" true
    (plain_c |> member "keeperGroup" = `Null);
  (* Per-request memoization: every entity store loaded AT MOST ONCE! *)
  List.iter
    (fun label ->
      let count =
        match Hashtbl.find_opt load_counts label with
        | Some n -> n
        | None -> 0
      in
      Alcotest.(check int)
        (Printf.sprintf "per-request memoized load count for %s" label)
        1 count)
    [ "goals"
    ; "tasks"
    ; "task_goal_map"
    ; "verification_runs"
    ; "goal_verification_runs"
    ; "keeper_groups"
    ];
  (* An edge whose store read raises fails the field with the detail the
     root of the edge's type names, as node(id:) does. *)
  let failure label = Failure (label ^ " store down") in
  let raising_resp =
    Graphql_api.For_testing.with_memo_load_observer
      (fun label ->
        match label with
        | "verification_runs" | "keeper_groups" -> raise (failure label)
        | _ -> ())
      (fun () ->
        exec_ok ~config
          (Printf.sprintf
             {|{
                 goalNode: node(id: %S) {
                   ... on Goal {
                     tasks {
                       lifecycle {
                         ... on TaskAwaitingVerification {
                           verificationRun { __typename }
                         }
                       }
                     }
                   }
                 }
                 mcpClients { clients { name keeperGroup { id } } }
               }|}
             gid))
  in
  Alcotest.(check (list string)) "each failed edge names its store's failure"
    (List.sort_uniq String.compare
       [ Printexc.to_string (failure "verification_runs")
       ; Printexc.to_string (failure "keeper_groups")
       ])
    (raising_resp |> member "errors" |> to_list
     |> List.map (fun e -> e |> member "message" |> to_string)
     |> List.sort_uniq String.compare);
  let raising_clients =
    raising_resp |> member "data" |> member "mcpClients" |> member "clients"
    |> to_list
  in
  Alcotest.(check (list string)) "the clients still list" [ "eg-client"; "eg-plain-client" ]
    (List.sort String.compare
       (List.filter_map
          (fun c ->
            match c |> member "name" |> to_string with
            | ("eg-client" | "eg-plain-client") as name -> Some name
            | _ -> None)
          raising_clients));
  (* A run whose Task the archive pass moved out of the backlog reaches that
     Task, as node(id:) does. *)
  ok_or_fail "archive a task"
    (Workspace_task_id.append_archive_tasks config
       [ make_test_task ~id:"eg-task-archived" ~title:"Archived task"
           ~created_at:"2026-01-01T00:00:03Z"
           (Masc_domain.Done
              { assignee = "eg-keeper"
              ; completed_at = "2026-01-02T00:00:00Z"
              ; notes = None
              })
       ]);
  Vrr.register_running vreg ~verification_id:"eg-vr-archived"
    ~task_id:"eg-task-archived" ~producer:"eg-keeper"
    ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-3" ~started_at:1700001003.0;
  let archived_resp =
    exec_ok ~config
      (Printf.sprintf
         {|{
             run: node(id: %S) { ... on VerificationRun { task { taskId } } }
             task: node(id: %S) { ... on Task { taskId } }
           }|}
         Graphql_node_ref.(encode (Verification_run "eg-vr-archived"))
         Graphql_node_ref.(encode (Task "eg-task-archived")))
  in
  let archived_data = archived_resp |> member "data" in
  Alcotest.(check (option string)) "node(id:) finds the archived Task"
    (Some "eg-task-archived")
    (archived_data |> member "task" |> member "taskId" |> to_string_option);
  Alcotest.(check (option string)) "VerificationRun.task finds it too"
    (Some "eg-task-archived")
    (archived_data |> member "run" |> member "task" |> member "taskId"
     |> to_string_option)

let test_entity_edge_resolution_budget_caps_cyclic_expansion () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Cyclic cap OK"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
         ~id:"budget-goal-1" ~title:"Cyclic Cap Goal" ~measure
         ~procedure:"Bound cyclic entity edges" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let tasks =
    List.init 15 (fun i ->
      let idx = i + 1 in
      make_test_task
        ~id:(Printf.sprintf "budget-task-%02d" idx)
        ~title:(Printf.sprintf "Budget task %d" idx)
        ~created_at:(Printf.sprintf "2026-01-01T00:00:%02dZ" idx)
        Masc_domain.Todo)
  in
  write_test_tasks config tasks;
  List.iter
    (fun (t : Masc_domain.task) ->
      ok_or_fail ("link " ^ t.id)
        (Workspace_goal_index.link_task_to_goal_result config
           ~goal_id:"budget-goal-1" ~task_id:t.id))
    tasks;
  let contains_substr ~needle haystack =
    let nlen = String.length needle in
    let hlen = String.length haystack in
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    nlen = 0 || loop 0
  in
  let has_budget_error resp =
    match resp |> member "errors" with
    | `List errs ->
        List.exists
          (fun e ->
            match e |> member "message" with
            | `String msg ->
                contains_substr ~needle:"entity edge resolution limit exceeded"
                  msg
            | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _
            | `List _ ->
                false)
          errs
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
        false
  in
  let gid = Graphql_node_ref.(encode (Goal "budget-goal-1")) in
  (* Shallow round-trip (15 tasks + 15 goal hops = 30 <= 2000) succeeds. *)
  let shallow_query =
    Printf.sprintf
      {|{ node(id: %S) { ... on Goal { id tasks { id goal { id } } } } }|}
      gid
  in
  let shallow_resp = exec_ok ~config shallow_query in
  Alcotest.(check bool) "shallow round-trip has no errors" true
    (shallow_resp |> member "errors" = `Null);
  Alcotest.(check int) "shallow round-trip returns 15 tasks" 15
    (shallow_resp |> member "data" |> member "node" |> member "tasks"
    |> to_list |> List.length);
  (* Deep cyclic Goal.tasks <-> Task.goal (15 + 225 + 3375 > 2000, depth 7 <= 16)
     must fail closed with the per-request entity edge budget error. *)
  let cyclic_tasks_query =
    Printf.sprintf
      {|{
          node(id: %S) {
            ... on Goal {
              tasks {
                goal {
                  tasks {
                    goal {
                      tasks { id }
                    }
                  }
                }
              }
            }
          }
        }|}
      gid
  in
  let cyclic_tasks_resp = exec_ok ~config cyclic_tasks_query in
  Alcotest.(check bool) "cyclic Goal.tasks trips entity edge budget" true
    (has_budget_error cyclic_tasks_resp);
  (* Deep cyclic Goal.tasksConnection <-> Task.goal (depth 13 <= 16) must also
     fail closed with the same per-request entity edge budget error. *)
  let cyclic_conn_query =
    Printf.sprintf
      {|{
          node(id: %S) {
            ... on Goal {
              tasksConnection {
                edges {
                  node {
                    goal {
                      tasksConnection {
                        edges {
                          node {
                            goal {
                              tasksConnection {
                                edges {
                                  node { id }
                                }
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }|}
      gid
  in
  let cyclic_conn_resp = exec_ok ~config cyclic_conn_query in
  Alcotest.(check bool) "cyclic Goal.tasksConnection trips entity edge budget"
    true (has_budget_error cyclic_conn_resp)

(* Explicit Yojson.Safe.t readers for Patchbay tests (avoid open Yojson.Safe.Util). *)
let gql_member key = function
  | `Assoc fields ->
      (match List.assoc_opt key fields with Some v -> v | None -> `Null)
  | other ->
      Alcotest.failf "expected JSON object for key %S, got %s" key
        (Yojson.Safe.to_string other)

let gql_string = function
  | `String s -> s
  | other ->
      Alcotest.failf "expected JSON string, got %s"
        (Yojson.Safe.to_string other)

let gql_string_opt = function
  | `Null -> None
  | `String s -> Some s
  | other ->
      Alcotest.failf "expected JSON string or null, got %s"
        (Yojson.Safe.to_string other)

let gql_int = function
  | `Int n -> n
  | other ->
      Alcotest.failf "expected JSON int, got %s" (Yojson.Safe.to_string other)

let gql_bool = function
  | `Bool b -> b
  | other ->
      Alcotest.failf "expected JSON bool, got %s" (Yojson.Safe.to_string other)

let gql_list = function
  | `List items -> items
  | other ->
      Alcotest.failf "expected JSON list, got %s" (Yojson.Safe.to_string other)

(* The Board store is one per process. A test that reads it opens it on its
   own base path and drops it afterwards. *)
let with_board ~base_path f =
  let drop () =
    Masc.Board.reset_global_for_test ();
    Masc.Board_dispatch.reset_for_test ()
  in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  drop ();
  Fun.protect ~finally:drop @@ fun () ->
  match
    Masc.Board_dispatch.init_jsonl ~base_path
      ~recipient_lookup:Masc.Recipient_lookup.unavailable ()
  with
  | Ok () -> f ()
  | Error
      ( Masc.Board_dispatch.Workspace_mismatch _
      | Masc.Board_dispatch.Workspace_binding_refused _ ) ->
      Alcotest.fail "the Board refused the test's base path"

let make_admin_caller ~narrowing () : Auth_gate.authenticated =
  { (make_worker_caller ~narrowing ()) with Auth_gate.role = Masc_domain.Admin }

(* [node(id:)] answers a caller the way the root field of the id's type does
   (RFC every-entity-is-a-node §3.1 points 2 and 4). A caller that root lets
   in is let in, and a missing object is null without an error. A caller it
   refuses gets the root's Forbidden message, for an object that exists and
   for one that does not. An id that names no Node object is null for every
   caller. Every request carries a Keeper read judge that reads every Keeper
   and a Board reader that reads every post, so the null of a
   KeeperToolApproval, a KeeperAsk or a Board object comes from its load, not
   from a missing judge or reader. *)
let test_node_answers_like_its_root () =
  with_workspace @@ fun ~base_path ~config ->
  with_board ~base_path @@ fun () ->
  write_test_tasks config
    [ make_test_task ~id:"root-parity-task" ~title:"Root parity"
        ~created_at:"2026-01-01T00:00:00Z" Masc_domain.Todo
    ];
  let root_query = function
    | Graphql_node_ref.Goal_node -> "{ goals { __typename } }"
    | Graphql_node_ref.Mcp_client_node -> "{ mcpClients { __typename } }"
    | Graphql_node_ref.Task_node -> "{ tasks { __typename } }"
    | Graphql_node_ref.Verification_run_node ->
        "{ verificationRuns { __typename } }"
    | Graphql_node_ref.Keeper_group_node -> "{ keeperGroups { __typename } }"
    | Graphql_node_ref.Goal_verification_review_run_node ->
        "{ goalVerificationRuns { __typename } }"
    | Graphql_node_ref.Keeper_tool_approval_node ->
        "{ keeperToolApprovals { __typename } }"
    | Graphql_node_ref.Wiki_page_node ->
        {|{ wikiPages(slugs: ["no-such-page"]) { __typename } }|}
    | Graphql_node_ref.Board_post_node
    | Graphql_node_ref.Board_comment_node
    | Graphql_node_ref.Attachment_node ->
        {|{ boardPost(id: "p-no-such-post") { __typename } }|}
    | Graphql_node_ref.Board_sub_board_node ->
        "{ boardSubBoards { __typename } }"
    | Graphql_node_ref.Repository_node -> "{ repositories { __typename } }"
    | Graphql_node_ref.Published_artifact_node ->
        Printf.sprintf "{ publishedArtifact(artifactId: %S) { __typename } }"
          ("artifact-" ^ String.make 32 '0')
    | Graphql_node_ref.Keeper_ask_node -> "{ keeperAsks { __typename } }"
    | Graphql_node_ref.Lane_addon_ask_node ->
        "{ laneAddonAsks { __typename } }"
    | Graphql_node_ref.Keeper_node -> "{ keepers { __typename } }"
    | Graphql_node_ref.Keeper_turn_node ->
        "{ connectorTurns(first: 1) { __typename } }"
  in
  let missing_ref = function
    | Graphql_node_ref.Goal_node -> Graphql_node_ref.Goal "no-such-goal"
    | Graphql_node_ref.Mcp_client_node ->
        Graphql_node_ref.Mcp_client "no-such-agent"
    | Graphql_node_ref.Task_node -> Graphql_node_ref.Task "no-such-task"
    | Graphql_node_ref.Verification_run_node ->
        Graphql_node_ref.Verification_run "no-such-run"
    | Graphql_node_ref.Keeper_group_node ->
        Graphql_node_ref.Keeper_group
          (Graphql_node_ref.Keeper_group_ref.Named "no-such-group")
    | Graphql_node_ref.Goal_verification_review_run_node ->
        Graphql_node_ref.Goal_verification_review_run "no-such-review"
    | Graphql_node_ref.Keeper_tool_approval_node ->
        Graphql_node_ref.Keeper_tool_approval "no-such-approval"
    | Graphql_node_ref.Wiki_page_node ->
        Graphql_node_ref.Wiki_page "no-such-page"
    | Graphql_node_ref.Board_post_node ->
        Graphql_node_ref.Board
          (Graphql_node_ref.Post
             (board_id_or_fail (Masc.Board.Post_id.of_string "p-no-such-post")))
    | Graphql_node_ref.Board_comment_node ->
        Graphql_node_ref.Board
          (Graphql_node_ref.Comment (Masc.Board.Comment_id.generate ()))
    | Graphql_node_ref.Board_sub_board_node ->
        Graphql_node_ref.Board
          (Graphql_node_ref.Sub_board
             (board_id_or_fail
                (Masc.Board.Sub_board_id.of_string "no-such-sub-board")))
    | Graphql_node_ref.Keeper_ask_node ->
        Graphql_node_ref.Keeper_ask
          { keeper_name = "no-such-keeper"; ask_id = "no-such-ask" }
    | Graphql_node_ref.Lane_addon_ask_node ->
        Graphql_node_ref.Lane_addon
          (Graphql_node_ref.Ask
             { declaration_id = "no-such-declaration"; ask_id = "no-such-ask" })
    | Graphql_node_ref.Attachment_node ->
        Graphql_node_ref.Attachment ("att_" ^ String.make 64 '0')
    | Graphql_node_ref.Repository_node ->
        Graphql_node_ref.Repository "no-such-repository"
    | Graphql_node_ref.Published_artifact_node ->
        Graphql_node_ref.Published_artifact ("artifact-" ^ String.make 32 '0')
    | Graphql_node_ref.Keeper_node ->
        (match Keeper_id.Keeper_name.of_string "no-such-keeper" with
         | Ok name -> Graphql_node_ref.Keeper name
         | Error reason -> Alcotest.failf "fixture Keeper name: %s" reason)
    | Graphql_node_ref.Keeper_turn_node ->
        Graphql_node_ref.Keeper_turn
          { keeper_name = "no-such-keeper"
          ; turn_ref = Ids.Turn_ref.make ~trace_id:"no-such-trace" ~absolute_turn:1
          }
  in
  let errors_of json =
    match gql_member "errors" json with `Null -> [] | errors -> gql_list errors
  in
  let forbidden_messages json =
    List.filter_map
      (fun error ->
        match gql_member "extensions" error with
        | `Assoc _ as extensions ->
            (match gql_member "code" extensions with
             | `String "FORBIDDEN" ->
                 Some (gql_string (gql_member "message" error))
             | _ -> None)
        | _ -> None)
      (errors_of json)
  in
  let run ?variables_json caller query =
    exec_ok ~config ~caller ~reads_keeper:(Fun.const true)
      ~board_reader:Masc_board_handlers.Board_access.Operator
      ~reads_attachment:(fun _ _ -> true) ?variables_json
      query
  in
  let error_messages json =
    List.map (fun e -> gql_string (gql_member "message" e)) (errors_of json)
  in
  let node_answer caller id =
    run caller
      ~variables_json:(`Assoc [ ("id", `String id) ])
      "query Q($id: ID!) { node(id: $id) { __typename } }"
  in
  let node_is_null label json =
    Alcotest.(check bool) label true
      (gql_member "node" (gql_member "data" json) = `Null)
  in
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-root-parity")
  in
  let refused =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "root-parity"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      ()
  in
  let allowed = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  List.iter
    (fun node_type ->
      let name = Graphql_node_ref.type_name node_type in
      let id = Graphql_node_ref.encode (missing_ref node_type) in
      let refused_root = forbidden_messages (run refused (root_query node_type)) in
      Alcotest.(check bool) (name ^ ": the root refuses the narrowed caller") true
        (refused_root <> []);
      let refused_node = node_answer refused id in
      Alcotest.(check (list string)) (name ^ ": node refuses as the root does")
        refused_root (forbidden_messages refused_node);
      node_is_null (name ^ ": a refused node is null") refused_node;
      let allowed_root = forbidden_messages (run allowed (root_query node_type)) in
      let allowed_node = node_answer allowed id in
      Alcotest.(check (list string)) (name ^ ": node lets in whom the root lets in")
        allowed_root (forbidden_messages allowed_node);
      Alcotest.(check (list string)) (name ^ ": a missing object has no error")
        [] (error_messages allowed_node);
      node_is_null (name ^ ": a missing object is null") allowed_node)
    Graphql_node_ref.all_of_node_type;
  let existing = Graphql_node_ref.(encode (Task "root-parity-task")) in
  Alcotest.(check string) "the allowed caller reads the existing Task" "Task"
    (gql_string
       (gql_member "__typename"
          (gql_member "node" (gql_member "data" (node_answer allowed existing)))));
  Alcotest.(check (list string))
    "an existing object is refused with the missing object's message"
    (forbidden_messages (node_answer refused (Graphql_node_ref.(encode (Task "no-such-task")))))
    (forbidden_messages (node_answer refused existing));
  List.iter
    (fun (label, id) ->
      let json = node_answer refused id in
      Alcotest.(check (list string)) (label ^ ": no error") []
        (error_messages json);
      node_is_null (label ^ ": null") json)
    [ ("not Base64", "%%%")
    ; ("unused padding bits set", "VGFzazphYh==")
    ; ("KeeperGroup with another field", Base64.encode_string "KeeperGroup:other")
    ; ("a type that is not a Node", Base64.encode_string "Query:root")
    ]

(* [verificationRuns] and [keeperGroups] answer [Unavailable] when their store
   read raises. [node(id:)] answers an id of either type with a field error
   that carries the same detail. The memo observer raises where the store
   read starts. *)
let test_node_fails_where_its_root_is_unavailable () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let errors_of json =
    match gql_member "errors" json with `Null -> [] | errors -> gql_list errors
  in
  List.iter
    (fun (label, root_field, unavailable, node_ref) ->
      let failure = Failure (label ^ " store down") in
      let raise_on observed = if String.equal observed label then raise failure in
      let root, node =
        Graphql_api.For_testing.with_memo_load_observer raise_on (fun () ->
            let root =
              exec_ok ~config
                (Printf.sprintf "{ %s { ... on %s { detail } } }" root_field
                   unavailable)
            in
            let node =
              exec_ok ~config
                ~variables_json:
                  (`Assoc
                    [ ("id", `String (Graphql_node_ref.encode node_ref)) ])
                "query Q($id: ID!) { node(id: $id) { __typename } }"
            in
            (root, node))
      in
      let detail =
        gql_string
          (gql_member "detail" (gql_member root_field (gql_member "data" root)))
      in
      Alcotest.(check string) (label ^ ": the root names the failure")
        (Printexc.to_string failure) detail;
      Alcotest.(check (list string)) (label ^ ": node fails with that detail")
        [ detail ]
        (List.map (fun e -> gql_string (gql_member "message" e)) (errors_of node));
      Alcotest.(check bool) (label ^ ": the failed node is null") true
        (gql_member "node" (gql_member "data" node) = `Null))
    [ ( "verification_runs", "verificationRuns", "VerificationRunsUnavailable",
        Graphql_node_ref.Verification_run "any-run" )
    ; ( "keeper_groups", "keeperGroups", "KeeperGroupsUnavailable",
        Graphql_node_ref.Keeper_group
          (Graphql_node_ref.Keeper_group_ref.Named "any-group") )
    ]

(* [Any_caller] lets every signed-in caller past the gate. [Query.node] alone
   may use it, because the Node type an id names makes its root's check. *)
let test_only_node_lets_any_caller_in () =
  Alcotest.(check (list (pair string string)))
    "the Any_caller rows" [ ("Query", "node") ]
    (List.filter_map
       (fun (parent, field, gate) ->
         match gate with
         | Graphql_api.Any_caller -> Some (parent, field)
         | Graphql_api.Holds _ | Graphql_api.Owns_provider
         | Graphql_api.Owns_keeper ->
             None)
       Graphql_api.field_permissions)

let test_patchbay_same_count_replacement () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let name = "masc_schedule_list" in
  let schema = List.find (fun (s : Masc_domain.tool_schema) -> String.equal s.name name)
      Tool_schemas_schedule.schemas in
  if not (Tool_dispatch.is_tag_registry_initialized ()) then (
    Masc.Unified_tool_registry.register_all ();
    Tool_dispatch.mark_tag_registry_initialized ());
  let original = Option.get (Tool_dispatch.lookup_tag name) in
  let install tag = Tool_dispatch.register_module_tag ~schemas:[schema] ~tag in
  Fun.protect ~finally:(fun () -> install original) @@ fun () ->
  let category () =
    exec_ok ~config ~allow_mutations:false
      {|{ patchbay { availableTools { toolName category } } }|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "availableTools"
    |> gql_list
    |> List.find (fun row -> String.equal name (gql_string (gql_member "toolName" row)))
    |> gql_member "category" |> gql_string in
  install Mod_schedule;
  let count = Tool_dispatch.tag_registry_count () in
  Alcotest.(check string) "first publication" "SCHEDULE" (category ());
  install Mod_wiki;
  Alcotest.(check int) "same size" count (Tool_dispatch.tag_registry_count ());
  Alcotest.(check string) "replacement" "WIKI" (category ())

(* The record keeps the channel of a post that called the owner, so its line
   can say which channel it came from. *)
let test_patchbay_passage_names_the_channel () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let from_jack = "keeper:desk.out.owner_mention" in
  let to_jack = "keeper:desk.in.inbox" in
  let ends : Patchbay_signal.cable_ends =
    { from_end = ok_or_fail "from jack" (Patchbay_first_class.parse_out_jack from_jack)
    ; to_end = ok_or_fail "to jack" (Patchbay_first_class.parse_in_jack to_jack)
    }
  in
  let line : Patchbay_passage.t =
    { at = Unix.gettimeofday ()
    ; patch_id = "calls"
    ; cable_id = "owner-called"
    ; ends
    ; envelope =
        Patchbay_connector_path.owner_mention_event ~keeper_name:"desk"
          ~channel_id:"C0123456789" ~event_id:"post-1"
    ; receiver =
        Patchbay_passage.Keeper
          { name = "desk"; wake = Patchbay_first_class.Wake_now }
    ; outcome = Patchbay_passage.Delivered { row_id = None }
    }
  in
  ok_or_fail "append"
    (Masc.Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir config) line);
  let newest =
    exec_ok ~config
      {|{
          patchbayCablePassages(patchId: "calls", cableId: "owner-called",
            fromJack: "keeper:desk.out.owner_mention", toJack: "keeper:desk.in.inbox", limit: 5) {
            ... on PatchbayCablePassageLines { newest { subjectKey channelId } }
          }
        }|}
    |> member "data" |> member "patchbayCablePassages" |> member "newest" |> to_list
  in
  Alcotest.(check (list (pair string (option string))))
    "the post and its channel"
    [ ("post-1", Some "C0123456789") ]
    (List.map
       (fun row ->
         ( row |> member "subjectKey" |> to_string
         , row |> member "channelId" |> to_string_option ))
       newest)

(* 14. Query.patchbay snapshot: groups, refused files, unresolved keepers,
       patches, availableTools and goalThroughput. *)
let test_patchbay_query () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let patches_dir = Filename.concat config_root "patches" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let query =
    {|{
        patchbay {
          groups {
            id name description instructions goals
            members { name status }
          }
          refusedGroups { idOrFile reason detail }
          unresolvedKeepers { keeperName rawGroup status detail }
          patches {
            id name description enabled authority { __typename editable } toml
            utilities {
              id kind gate
              branches { branch whenFilter }
            }
            cables { id fromJack toJack wake whenFilter excludeActor gate }
          }
          refusedPatches { idOrFile reason detail }
          availableTools { toolName category outPorts }
          availableAddons { runId installationId enabled title outputs actions inPorts outPorts }
          goalThroughput {
            activeGoalCount patchedGroupCount idleVoiceCount busyVoiceCount
            activeCableCount linkedGoalIds
          }
        }
      }|}
  in
  let empty_snap =
    exec_ok ~config ~allow_mutations:false query
    |> gql_member "data" |> gql_member "patchbay"
  in
  Alcotest.(check int)
    "empty groups" 0 (List.length (gql_list (gql_member "groups" empty_snap)));
  Alcotest.(check int)
    "empty patches" 0 (List.length (gql_list (gql_member "patches" empty_snap)));
  let tools = gql_list (gql_member "availableTools" empty_snap) in
  Alcotest.(check bool)
    "availableTools populated from live registry" true (List.length tools > 0);
  Alcotest.(check bool)
    "availableTools includes masc_transition with succeeded port" true
    (List.exists
       (fun row ->
         String.equal (gql_string (gql_member "toolName" row)) "masc_transition"
         && List.mem "tool:masc_transition.out.succeeded"
              (List.map gql_string (gql_list (gql_member "outPorts" row))))
       tools);
  (* Populate groups, keepers and patches. *)
  mkdir_p groups_dir;
  mkdir_p patches_dir;
  mkdir_p keepers_dir;
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"Code review voices\"\n\
     instructions = \"Review diffs\"\ngoals = [\"goal-alpha\"]\n";
  write_raw (Filename.concat groups_dir "broken.toml") "[group\n";
  write_raw (Filename.concat groups_dir "Bad_Name.toml")
    "[group]\nname = \"Bad\"\n";
  write_raw (Filename.concat keepers_dir "k-rev.toml")
    "[keeper]\nname = \"k-rev\"\ngroup = \"reviewers\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat keepers_dir "k-missing.toml")
    "[keeper]\nname = \"k-missing\"\ngroup = \"ghost\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat keepers_dir "k-invalid.toml")
    "[keeper]\nname = \"k-invalid\"\ngroup = \"Not A Slug\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat keepers_dir "k-unreadable.toml")
    "[keeper]\nname = \"k-unreadable\"\ngroup = \"broken\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat patches_dir "review-loop.toml")
    "[patch]\nname = \"Review Loop\"\ndescription = \"Route tasks\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"now\"\n\
     when = \"goal:goal-alpha\"\nexclude_actor = true\n";
  write_raw (Filename.concat patches_dir "bad-patch.toml")
    "[patch]\nname = \"Bad\"\nunknown_key = true\n";
  let snap =
    exec_ok ~config ~allow_mutations:false query
    |> gql_member "data" |> gql_member "patchbay"
  in
  let groups = gql_list (gql_member "groups" snap) in
  Alcotest.(check int) "1 valid group" 1 (List.length groups);
  let rev = List.hd groups in
  Alcotest.(check string) "group id" "reviewers" (gql_string (gql_member "id" rev));
  let members = gql_list (gql_member "members" rev) in
  Alcotest.(check int) "1 reviewer member" 1 (List.length members);
  Alcotest.(check string)
    "a declared Keeper that does not run is STOPPED" "STOPPED"
    (gql_string (gql_member "status" (List.hd members)));
  Alcotest.(check int)
    "2 refused groups (Bad_Name.toml + broken)" 2
    (List.length (gql_list (gql_member "refusedGroups" snap)));
  let unresolved =
    gql_list (gql_member "unresolvedKeepers" snap)
    |> List.map (fun u ->
           ( gql_string (gql_member "keeperName" u)
           , gql_string (gql_member "status" u) ))
  in
  Alcotest.(check (list (pair string string)))
    "unresolved keepers closed enum statuses"
    [ ("k-invalid", "INVALID_REFERENCE")
    ; ("k-missing", "MISSING_GROUP")
    ; ("k-unreadable", "UNREADABLE_GROUP")
    ]
    unresolved;
  Alcotest.(check int)
    "1 valid patch" 1 (List.length (gql_list (gql_member "patches" snap)));
  Alcotest.(check int)
    "1 refused patch" 1
    (List.length (gql_list (gql_member "refusedPatches" snap)));
  let tp = gql_member "goalThroughput" snap in
  Alcotest.(check int) "patchedGroupCount" 1 (gql_int (gql_member "patchedGroupCount" tp));
  Alcotest.(check int) "idleVoiceCount" 0 (gql_int (gql_member "idleVoiceCount" tp));
  Alcotest.(check int) "busyVoiceCount" 0 (gql_int (gql_member "busyVoiceCount" tp));
  Alcotest.(check int) "activeCableCount" 1 (gql_int (gql_member "activeCableCount" tp));
  Alcotest.(check (list string))
    "linkedGoalIds" [ "goal-alpha" ]
    (List.map gql_string (gql_list (gql_member "linkedGoalIds" tp)))

(* Mutation.savePatch with createOnly writes only when no patch file holds the
   id, whether that file parses or not. *)
let test_patchbay_save_create_only () =
  with_workspace @@ fun ~base_path ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_mut =
    {|mutation SavePatch($id: String!, $toml: String!, $createOnly: Boolean,
                         $expectedRevision: String) {
        savePatch(id: $id, toml: $toml, createOnly: $createOnly,
                  expectedRevision: $expectedRevision) {
          __typename
          ... on SavePatchSuccess { patch { id name revision } }
          ... on PatchAlreadyExists { id }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let run_save ?create_only ?expected_revision ~id ~toml () =
    let flag =
      match create_only with
      | None -> []
      | Some value -> [ ("createOnly", `Bool value) ]
    in
    let expected =
      match expected_revision with
      | None -> []
      | Some value -> [ ("expectedRevision", value) ]
    in
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc ([ ("id", `String id); ("toml", `String toml) ] @ flag @ expected))
      save_mut
    |> gql_member "data" |> gql_member "savePatch"
  in
  let toml_named name =
    Printf.sprintf
      "[patch]\nname = %S\ndescription = \"\"\nenabled = true\n\
       operator_authority = false\n\n\
       [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      name
  in
  let typename result = gql_string (gql_member "__typename" result) in
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let patch_path id =
    Filename.concat (Filename.concat config_root "patches") (id ^ ".toml")
  in
  let stored id = In_channel.with_open_bin (patch_path id) In_channel.input_all in
  (* A free id is taken by the first createOnly save. *)
  let first =
    run_save ~create_only:true ~expected_revision:`Null ~id:"patch-1"
      ~toml:(toml_named "First") ()
  in
  Alcotest.(check string) "first createOnly save" "SavePatchSuccess" (typename first);
  let first_file = stored "patch-1" in
  (* A second editor that still thinks patch-1 is free is refused, and the
     stored patch is untouched. *)
  let second =
    run_save ~create_only:true ~id:"patch-1" ~toml:(toml_named "Second") ()
  in
  Alcotest.(check string)
    "second createOnly save is refused" "PatchAlreadyExists" (typename second);
  Alcotest.(check string)
    "refusal names the id" "patch-1" (gql_string (gql_member "id" second));
  Alcotest.(check string) "stored patch is unchanged" first_file (stored "patch-1");
  let revision result = gql_string (gql_member "revision" (gql_member "patch" result)) in
  let edit ?create_only base name =
    run_save ?create_only ~id:"patch-1" ~expected_revision:(`String (revision base))
      ~toml:(toml_named name) ()
  in
  let refused label result =
    Alcotest.(check string) label "PatchValidationFailure" (typename result)
  in
  refused "create and replace are incompatible" (edit ~create_only:true first "Both");
  let concurrent = edit first "Concurrent" in
  Alcotest.(check string) "replace the revision read" "SavePatchSuccess" (typename concurrent);
  let revised = stored "patch-1" in
  refused "a stale tab cannot replace the file" (edit first "Old");
  Alcotest.(check string) "the other edit survives" revised (stored "patch-1");
  let delete id expected_revision =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc [ ("id", `String id); ("expectedRevision", `String expected_revision) ])
      {|mutation DeletePatch($id: String!, $expectedRevision: String) {
          deletePatch(id: $id, expectedRevision: $expectedRevision) {
            __typename
            ... on DeletePatchSuccess { id }
            ... on PatchNotFound { id }
            ... on PatchValidationFailure { reason }
          }
        }|}
    |> gql_member "data" |> gql_member "deletePatch"
  in
  refused "stale confirmation cannot delete" (delete "patch-1" (revision first));
  Alcotest.(check string) "preserved for the other tab" revised (stored "patch-1");
  Alcotest.(check string) "delete the version shown" "DeletePatchSuccess"
    (typename (delete "patch-1" (revision concurrent)));
  Alcotest.(check string) "a repeated delete finds no file" "PatchNotFound"
    (typename (delete "patch-1" (revision concurrent)));
  refused "a deleted file stays deleted" (edit concurrent "Recreated");
  Alcotest.(check bool) "no resurrection" false (Sys.file_exists (patch_path "patch-1"));
  (* Without the flag, and with it false, the same id is replaced as before. *)
  let replaced = run_save ~id:"patch-1" ~toml:(toml_named "Replaced") () in
  Alcotest.(check string) "plain save replaces" "SavePatchSuccess" (typename replaced);
  Alcotest.(check string)
    "replaced name" "Replaced"
    (gql_string (gql_member "name" (gql_member "patch" replaced)));
  let replaced_again =
    run_save ~create_only:false ~id:"patch-1" ~toml:(toml_named "Again") ()
  in
  Alcotest.(check string)
    "createOnly false replaces" "SavePatchSuccess" (typename replaced_again);
  (* A file that does not parse is missing from the listed patches, and still
     holds its id. Repair must account for the unreadable rules. *)
  write_raw (patch_path "patch-2") "this is not a patch\n";
  let over_unreadable =
    run_save ~create_only:true ~id:"patch-2" ~toml:(toml_named "Over") ()
  in
  Alcotest.(check string)
    "createOnly over an unreadable file is refused" "PatchAlreadyExists"
    (typename over_unreadable);
  Alcotest.(check string)
    "unreadable file is unchanged" "this is not a patch\n" (stored "patch-2");
  List.iter
    (fun original ->
      write_raw (patch_path "patch-2") original;
      let repair toml = run_save ~id:"patch-2" ~toml () in
      let fixed = toml_named "Fixed" in
      refused "unreadable file no longer matches" (delete "patch-2" (revision first));
      Alcotest.(check string) "no deletion without a match" original (stored "patch-2");
      refused "unknown rules cannot be discarded by omission" (repair fixed);
      Alcotest.(check string) "preserved for repair" original (stored "patch-2");
      Alcotest.(check string) "explicit repair" "SavePatchSuccess"
        (typename (repair ("outside_text = []\n" ^ fixed))))
    [ "this is not a patch\n"; toml_named "Invalid" ^ "\n[outside_text]\n" ]

(* The [patchbay] notices an observer hears while [f] runs. *)
let heard_patchbay_notices ~id f =
  let heard = ref 0 in
  Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Masc.Sse.external_event) ->
      match event.ext_payload with
      | `Assoc fields
        when List.assoc_opt "type" fields
             = Some (`String Masc.Workspace_dataset_event.event_type)
             && Masc.Workspace_dataset_event.of_fields fields
                = Ok Masc.Workspace_dataset_event.Patchbay ->
          incr heard
      | _ -> ())
    ();
  Fun.protect
    ~finally:(fun () -> Masc.Sse.unsubscribe_external id)
    (fun () ->
      let answer = f () in
      (answer, !heard))

(* A patchbay mutation that stores something tells the open racks to read
   again with one notice; a refused one stored nothing and sends none. A
   group seat is announced by the Keeper snapshot invalidation, wired as the
   server wires it, so a seat write sends one notice, not two. *)
let test_patchbay_mutations_announce_only_what_they_store () =
  with_workspace @@ fun ~base_path ~config ->
  Masc.Workspace_dataset_event.install_store_observers ();
  mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  write_raw
    (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "alpha")
    "[keeper]\ninstructions = \"Seated by the test.\"\n";
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let mutate ~label ~field ~variables query =
    heard_patchbay_notices ~id:("patchbay-notice:" ^ label) (fun () ->
        exec_ok ~config ~caller:admin ~variables_json:(`Assoc variables) query
        |> gql_member "data" |> gql_member field |> gql_member "__typename"
        |> gql_string)
  in
  let expect label ~answer ~notices (got_answer, got_notices) =
    Alcotest.(check string) (label ^ ": answer") answer got_answer;
    Alcotest.(check int) (label ^ ": patchbay notices") notices got_notices
  in
  let save ~label toml =
    mutate ~label ~field:"savePatch"
      ~variables:[ ("id", `String "announced"); ("toml", `String toml) ]
      {|mutation($id: String!, $toml: String!) {
          savePatch(id: $id, toml: $toml) { __typename } }|}
  in
  let delete ~label =
    mutate ~label ~field:"deletePatch"
      ~variables:[ ("id", `String "announced") ]
      {|mutation($id: String!) { deletePatch(id: $id) { __typename } }|}
  in
  let save_group ~label goals =
    mutate ~label ~field:"saveKeeperGroup"
      ~variables:
        [ ("id", `String "builders")
        ; ("name", `String "Builders")
        ; ("description", `String "")
        ; ("instructions", `String "")
        ; ("goals", `List (List.map (fun goal -> `String goal) goals))
        ]
      {|mutation($id: String!, $name: String!, $description: String!,
                 $instructions: String!, $goals: [String!]!) {
          saveKeeperGroup(id: $id, name: $name, description: $description,
                          instructions: $instructions, goals: $goals) {
            __typename } }|}
  in
  let delete_group ~label =
    mutate ~label ~field:"deleteKeeperGroup"
      ~variables:[ ("id", `String "builders") ]
      {|mutation($id: String!) { deleteKeeperGroup(id: $id) { __typename } }|}
  in
  let seat ~label group =
    mutate ~label ~field:"setKeeperGroup"
      ~variables:
        [ ("keeperName", `String "alpha")
        ; ("groupId", match group with Some id -> `String id | None -> `Null)
        ]
      {|mutation($keeperName: String!, $groupId: String) {
          setKeeperGroup(keeperName: $keeperName, groupId: $groupId) {
            __typename } }|}
  in
  let stored_toml =
    "[patch]\nname = \"Announced\"\ndescription = \"\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  expect "a stored patch" ~answer:"SavePatchSuccess" ~notices:1
    (save ~label:"save" stored_toml);
  expect "a refused patch" ~answer:"PatchValidationFailure" ~notices:0
    (save ~label:"save-refused" "this is not a patch\n");
  expect "a removed patch" ~answer:"DeletePatchSuccess" ~notices:1
    (delete ~label:"delete");
  expect "a patch that is not there" ~answer:"PatchNotFound" ~notices:0
    (delete ~label:"delete-missing");
  expect "a stored group" ~answer:"SaveKeeperGroupSuccess" ~notices:1
    (save_group ~label:"group" []);
  expect "a refused group" ~answer:"KeeperGroupValidationFailure" ~notices:0
    (save_group ~label:"group-refused" [ "goal-does-not-exist" ]);
  expect "a Keeper seated in the group" ~answer:"SetKeeperGroupSuccess" ~notices:1
    (seat ~label:"seat" (Some "builders"));
  expect "a seat in a group that is not there" ~answer:"KeeperGroupNotFound"
    ~notices:0
    (seat ~label:"seat-missing" (Some "no-such-group"));
  expect "a group that still has a member" ~answer:"GroupHasMembers" ~notices:0
    (delete_group ~label:"group-delete-held");
  expect "a Keeper unseated" ~answer:"SetKeeperGroupSuccess" ~notices:1
    (seat ~label:"unseat" None);
  expect "a removed group" ~answer:"DeleteKeeperGroupSuccess" ~notices:1
    (delete_group ~label:"group-delete");
  expect "a group that is not there" ~answer:"KeeperGroupNotFound" ~notices:0
    (delete_group ~label:"group-delete-missing")

(* 15. Mutation.savePatch / deletePatch enforce strict TOML validation and
       2-tier authority (Worker -> Keeper vs Admin -> Operator). *)
let test_patchbay_fusion_template_edit_and_save () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root = Filename.concat (Filename.concat base_path ".masc") "config" in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  mkdir_p config_root;
  let runtime = Filename.concat config_root Config_dir_resolver.runtime_toml_filename in
  write_raw runtime {|[fusion]
enabled = true
[fusion.presets.workshop]
panel = ["review-one", "review-two"]
panel_system_prompt = "Private panel prompt."
judge = "review-final"
judge_system_prompt = "Private judge prompt."
[[fusion.presets.workshop.judges]]
label = "left"
model = "review-judge"
system_prompt = "Left lens."
[[fusion.presets.workshop.judges]]
label = "right"
model = "review-judge"
system_prompt = "Right lens."
|};
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let list_templates caller =
    exec_ok ~config ~caller {|{ patchbay { templates { templateId patch { toml
      utilities { id kind fusionPreset fusionMember } } } } }|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "templates" |> gql_list in
  let is_workshop row = gql_member "templateId" row = `String "fusion-workshop" in
  let row = List.find is_workshop (list_templates admin) |> gql_member "patch" in
  Alcotest.(check bool) "raw operator Fusion catalog stays scoped" false
    (List.exists is_workshop (list_templates worker));
  let seats = gql_list (gql_member "utilities" row) in
  let seat kind member = List.find (fun u -> gql_member "kind" u = `String kind
    && gql_member "fusionMember" u = member && gql_member "fusionPreset" u = `String "workshop") seats
    |> gql_member "id" |> gql_string in
  let panel = seat "FUSION_PANEL" (`String "review-one") in
  let judge = seat "FUSION_JUDGE" (`String (Fusion_policy.panelist_id ~label:"left" ~model:"review-judge")) in
  let terminal = seat "FUSION_FINAL" `Null in
  let original = gql_member "toml" row |> gql_string in
  let doc = match Patchbay_toml.parse_toml ~id:"editable-workshop" original with
    | Ok doc -> doc | Error e -> Alcotest.fail (Patchbay_toml.parse_error_to_string e) in
  let wire_from key = "utility:" ^ key ^ ".out.fire" and wire_to key = "utility:" ^ key ^ ".in.trigger" in
  let matches a b (c:Patchbay_signal.cable) =
    Patchbay_first_class.out_jack_to_string c.from_jack = wire_from a
    && Patchbay_first_class.in_jack_to_string c.to_jack = wire_to b in
  Alcotest.(check bool) "a real configured panel feeds its first judge" true
    (List.exists (matches panel judge) doc.cables);
  Alcotest.(check bool) "first judge feeds the configured final judge" true
    (List.exists (matches judge terminal) doc.cables);
  let edited = { doc with enabled=true; cables=List.filter (fun c -> not (matches panel judge c)) doc.cables } in
  let toml = Patchbay_toml.to_toml_string edited in
  let save caller = exec_ok ~config ~caller ~variables_json:(`Assoc ["t",`String toml])
    {|mutation($t:String!) { savePatch(id:"editable-workshop",toml:$t) { __typename
        ... on SavePatchSuccess {patch {toml}} ... on PatchValidationFailure {reason} } }|}
    |> gql_member "data" |> gql_member "savePatch" in
  let admitted = save admin in
  Alcotest.(check string) "operator saves an edited effective graph" "SavePatchSuccess"
    (gql_string (gql_member "__typename" admitted));
  let saved = exec_ok ~config ~caller:admin "{ patchbay { patches {id toml} } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches" |> gql_list
    |> List.find (fun patch -> gql_member "id" patch = `String "editable-workshop")
    |> gql_member "toml" |> gql_string in
  Alcotest.(check string) "reread keeps the edited directed cables and the exact seats" toml saved;
  Alcotest.(check string) "a Keeper cannot edit the protected graph" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" (save worker)))

(* An enabled patch that breaks a walk law is refused with the law's name and
   the walk it is about, so a client shows the law in its own words. The same
   patch switched off is saved: the laws are checked for a patch that runs. *)
let test_patchbay_save_names_the_walk_laws_it_refuses () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_mut =
    {|mutation SavePatch($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on PatchWalkLawFailure { refusals { law walk keeper } }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let save ~enabled =
    let toml =
      Printf.sprintf
        "[patch]\nname = \"Walk Law\"\ndescription = \"\"\nenabled = %b\n\
         operator_authority = true\n\n\
         [[walks]]\nid = \"solo\"\nkeeper = \"alpha\"\nreview = \"ghost\"\n"
        enabled
    in
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc [ ("id", `String "walk-law"); ("toml", `String toml) ])
      save_mut
    |> gql_member "data" |> gql_member "savePatch"
  in
  let refused = save ~enabled:true in
  Alcotest.(check string)
    "an enabled patch whose walk names a reviewer it does not declare"
    "PatchWalkLawFailure"
    (gql_string (gql_member "__typename" refused));
  Alcotest.(check bool)
    "REVIEW_MISSING names the walk and no Keeper" true
    (gql_member "refusals" refused |> gql_list
    |> List.exists (fun refusal ->
           gql_member "law" refusal = `String "REVIEW_MISSING"
           && gql_member "walk" refusal = `String "solo"
           && gql_member "keeper" refusal = `Null));
  Alcotest.(check string)
    "the same patch switched off is saved" "SavePatchSuccess"
    (gql_string (gql_member "__typename" (save ~enabled:false)))

(* Whoever may change a Keeper's Slack guests is told that no patch opens the
   Keeper to them, and nobody else is. *)
let test_patchbay_shut_guest_paths () =
  let module F = Masc_test_rbac_fixture in
  with_workspace @@ fun ~base_path ~config ->
  F.with_fixture ~base_path ~operator_keepers:[ "luna"; "without-guests"; "removed" ]
  @@ fun fx ->
  F.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"nova-keeper"
    ~engine_name:"nova";
  mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  List.iter
    (fun keeper ->
      write_raw
        (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper)
        "[keeper]\ninstructions = \"Answers.\"\n")
    [ "luna"; "without-guests"; "nova" ];
  let told = ref 0 in
  let stop_telling =
    Masc.Patchbay_connector_gate.subscribe_connector_paths_changed (fun () -> incr told)
  in
  let previous = Env_config_slack.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      stop_telling ();
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  (* An open rack reads again only when it is told. *)
  let tells label change =
    let before = !told in
    let answer = change () in
    Alcotest.(check bool) (label ^ " is told") true (!told > before);
    answer
  in
  let team = "T0TEAM1" in
  let install keeper_name app_id =
    let bot : Slack_app.bot_identity =
      { bot_user_id = "U" ^ app_id; bot_app_id = app_id; team_id = team
      ; bot_name = None; team_name = None }
    in
    Slack_apps.upsert_keeper_app ~keeper_name
      (Slack_apps.Starting { bot_token = "xoxb-" ^ keeper_name });
    match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some app_id) with
    | Ok () -> ()
    | Error _ -> Alcotest.failf "%s failed to open" keeper_name
  in
  let register ~keeper ~owner ~user ~app_id =
    install keeper app_id;
    tells ("owner of " ^ keeper) (fun () ->
        F.register_slack_owner fx ~keeper ~owner ~team ~user ~app_id)
  in
  let luna_link = register ~keeper:"luna" ~owner:fx.admin_user_id ~user:"UADMIN" ~app_id:"ALUNA" in
  ignore (register ~keeper:"removed" ~owner:fx.admin_user_id ~user:"UADMIN" ~app_id:"AOLD");
  ignore (register ~keeper:"nova" ~owner:fx.worker_user_id ~user:"UWORKER" ~app_id:"ANOVA");
  let let_in author keeper =
    tells ("a guest of " ^ keeper) (fun () ->
        Authz_slack_guest.grant fx.zone ~author
          ~engine_name:(id_or_fail keeper (Authz_types.Engine_name.of_string keeper))
          ~subject:
            (Authz_slack_guest_event.By_code
               { owner_link = F.slack_owner_link fx ~keeper
               ; team_id = id_or_fail "team" (Authz_types.Slack_team_id.of_string team)
               ; slack_user_id = id_or_fail "user" (Authz_types.Slack_user_id.of_string "U0GUEST1")
               })
          ~draw:(fun () -> "guest-of-" ^ keeper)
        |> Result.map_error Authz_write.error_to_string
        |> ok_or_fail "a guest")
  in
  let (_ : Authz_types.Slack_guest_grant_id.t) = let_in fx.admin_user_id "luna" in
  let (_ : Authz_types.Slack_guest_grant_id.t) = let_in fx.admin_user_id "removed" in
  let guest_of_nova = let_in fx.worker_user_id "nova" in
  let signed_in user_id (caller : Auth_gate.authenticated) =
    { caller with Auth_gate.principal = Authz_types.Principal.Human user_id }
  in
  let admin = signed_in fx.admin_user_id (make_admin_caller ~narrowing:Auth.Unnarrowed ()) in
  let owner = signed_in fx.worker_user_id (make_worker_caller ~narrowing:Auth.Unnarrowed ()) in
  let another = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let shut caller =
    exec_ok ~config ~caller
      "{ patchbay { shutGuestPaths { keeperName reason patchId } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "shutGuestPaths"
    |> gql_list
    |> List.map (fun path ->
           String.concat " "
             [ gql_string (gql_member "keeperName" path)
             ; gql_string (gql_member "reason" path)
             ; Option.value ~default:"-" (gql_string_opt (gql_member "patchId" path))
             ])
  in
  let path ~enabled ~vouched keeper =
    Printf.sprintf
      "[patch]\nname = \"Guests\"\nenabled = %b\n%s\n\n\
       [[cables]]\nid = \"in\"\nfrom = \"keeper:%s.out.connector_message\"\n\
       to = \"keeper:%s.in.connector_turn\"\n\n\
       [[cables]]\nid = \"out\"\nfrom = \"keeper:%s.out.connector_answer\"\n\
       to = \"keeper:%s.in.connector_reply\"\nreview = \"\"\n"
      enabled vouched keeper keeper keeper keeper
  in
  let save ~caller ~keeper ~enabled ~operator =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc
          [ ("id", `String (keeper ^ "-guests"))
          ; ( "toml",
              `String
                (path ~enabled keeper
                   ~vouched:(Printf.sprintf "operator_authority = %b" operator)) )
          ])
      {|mutation($id: String!, $toml: String!) { savePatch(id: $id, toml: $toml) { __typename } }|}
    |> gql_member "data" |> gql_member "savePatch" |> gql_member "__typename"
    |> gql_string
    |> Alcotest.(check string) (keeper ^ "'s path is saved") "SavePatchSuccess"
  in
  Alcotest.(check (list string)) "an admin reads the operator's Keeper that has a file"
    [ "luna NOT_WIRED -" ] (shut admin);
  Alcotest.(check (list string)) "a person reads their own"
    [ "nova NOT_WIRED -" ] (shut owner);
  Alcotest.(check (list string)) "another person reads none" [] (shut another);
  save ~caller:admin ~keeper:"luna" ~enabled:true ~operator:true;
  save ~caller:owner ~keeper:"nova" ~enabled:false ~operator:false;
  Alcotest.(check (list string)) "a path that is on is not listed" [] (shut admin);
  Alcotest.(check (list string)) "one that is off names its patch"
    [ "nova TURNED_OFF nova-guests" ] (shut owner);
  (* A save refuses a person's patch on an operator's Keeper. One that is
     stored all the same opens nothing. *)
  write_raw
    (Filename.concat
       (Patchbay_toml.patches_dir
          ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path))
       "luna-guests.toml")
    (path ~enabled:true "luna"
       ~vouched:
         (Printf.sprintf "owner = %S" (Authz_types.User_id.to_string fx.worker_user_id)));
  Alcotest.(check (list string)) "one that may not open the Keeper names its patch"
    [ "luna NOT_VOUCHED luna-guests" ] (shut admin);
  install "luna" "AREPLACEMENT";
  Alcotest.(check (list string)) "another app has no guests" [] (shut admin);
  install "luna" "ALUNA";
  Alcotest.(check (list string)) "the original app retains its guests"
    [ "luna NOT_VOUCHED luna-guests" ] (shut admin);
  tells "owner unlinked" (fun () ->
      Authz_slack_link.unlink fx.zone ~person:fx.admin_user_id luna_link
      |> Result.map_error Authz_write.error_to_string
      |> ok_or_fail "the owner unlinks Slack");
  Alcotest.(check (list string)) "an unlinked owner has no guest path" [] (shut admin);
  tells "a guest let out" (fun () ->
      Authz_slack_guest.revoke fx.zone ~author:fx.worker_user_id guest_of_nova
      |> Result.map_error Authz_write.error_to_string
      |> ok_or_fail "the guest is let out");
  Alcotest.(check (list string)) "a Keeper with no guest left is not listed" []
    (shut owner)

let test_patchbay_save_and_delete_patch_authority () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_mut =
    {|mutation SavePatch($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on SavePatchSuccess {
            patch {
              id name enabled toml
              authority { __typename editable ... on PatchbayOwnedPatch { owner mine } }
              cables { id fromJack toJack wake whenFilter excludeActor }
            }
          }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let delete_mut =
    {|mutation DeletePatch($id: String!) {
        deletePatch(id: $id) {
          __typename
          ... on DeletePatchSuccess { id }
          ... on PatchNotFound { id }
          ... on PatchAuthorityDenied { reason }
          ... on PatchValidationFailure { reason }
        }
      }|}
  in
  let run_save ~caller ~id ~toml =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      save_mut
    |> gql_member "data" |> gql_member "savePatch"
  in
  let run_delete ~caller ~id =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("id", `String id) ])
      delete_mut
    |> gql_member "data" |> gql_member "deletePatch"
  in
  let normal_toml =
    "[patch]\nname = \"Worker Wire\"\ndescription = \"\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  let r_ok = run_save ~caller:worker ~id:"worker-wire" ~toml:normal_toml in
  Alcotest.(check string)
    "worker saves normal patch" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r_ok));
  Alcotest.(check string)
    "saved patch id" "worker-wire"
    (gql_string (gql_member "id" (gql_member "patch" r_ok)));
  (* A worker's new patch is theirs (RFC-a-persons-patch-reaches-their-own-keepers
     2.2): they edit it, the operator reads it as another person's and only
     deletes it. *)
  let owned = gql_member "authority" (gql_member "patch" r_ok) in
  Alcotest.(check (pair string (pair bool bool)))
    "a worker's new patch is theirs to edit"
    ("PatchbayOwnedPatch", (true, true))
    ( gql_string (gql_member "__typename" owned),
      (gql_bool (gql_member "mine" owned), gql_bool (gql_member "editable" owned)) );
  (* [admin] shares the worker's user id; another person and the test
     operator read the patch as someone else's. *)
  let other_person =
    { worker with
      Auth_gate.principal =
        Authz_types.Principal.Human
          (id_or_fail "user_id" (Authz_types.User_id.of_string "user-gql-2"))
    }
  in
  let read_by ?caller () =
    exec_ok ~config ?caller
      "{ patchbay { patches { id authority { editable ... on PatchbayOwnedPatch { mine } } } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
    |> List.find (fun patch -> gql_member "id" patch = `String "worker-wire")
    |> gql_member "authority"
  in
  List.iter
    (fun (label, read) ->
      Alcotest.(check (pair bool bool)) label (false, false)
        (gql_bool (gql_member "mine" read), gql_bool (gql_member "editable" read)))
    [
      ("another person reads it as not theirs to edit", read_by ~caller:other_person ());
      ("the operator reads it as not theirs to edit", read_by ());
    ];
  Alcotest.(check (list string))
    "another person's save and the operator's save over it are refused"
    [ "PatchAuthorityDenied"; "PatchAuthorityDenied" ]
    (List.map
       (fun save -> gql_string (gql_member "__typename" (save ())))
       [
         (fun () -> run_save ~caller:other_person ~id:"worker-wire" ~toml:normal_toml);
         (fun () ->
           exec_ok ~config
             ~variables_json:
               (`Assoc [ ("id", `String "worker-wire"); ("toml", `String normal_toml) ])
             save_mut
           |> gql_member "data" |> gql_member "savePatch");
       ]);
  (* The editor sends its document without an owner line; the draft reads
     with the authority a save by its reader would store. *)
  let draft_by ?caller () =
    exec_ok ~config ?caller
      ~variables_json:
        (`Assoc [ ("id", `String "worker-wire"); ("toml", `String normal_toml) ])
      {|query($id: String!, $toml: String!) {
          patchbayDraft(patchId: $id, toml: $toml) {
            ... on PatchbayDraftView {
              patch { authority { __typename editable ... on PatchbayOwnedPatch { mine } } }
            }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbayDraft" |> gql_member "patch"
    |> gql_member "authority"
  in
  List.iter
    (fun (label, expected, read) ->
      Alcotest.(check (pair string (pair bool bool))) label expected
        ( gql_string (gql_member "__typename" read),
          (gql_bool (gql_member "mine" read), gql_bool (gql_member "editable" read)) ))
    [
      ( "the owner's draft without an owner line is still theirs to edit",
        ("PatchbayOwnedPatch", (true, true)), draft_by ~caller:worker () );
      ( "another person's draft of it is the owner's and not theirs to edit",
        ("PatchbayOwnedPatch", (false, false)), draft_by ~caller:other_person () );
      ( "the operator's draft of it is the owner's and not theirs to edit",
        ("PatchbayOwnedPatch", (false, false)), draft_by () );
    ];
  let service =
    { worker with
      Auth_gate.principal =
        Authz_types.Principal.Service
          (id_or_fail "service_id" (Authz_types.Service_id.of_string "svc-gql-1"))
    }
  in
  Alcotest.(check string)
    "a service's new patch is shared" "PatchbaySharedPatch"
    (gql_string
       (gql_member "__typename"
          (gql_member "authority"
             (gql_member "patch"
                (run_save ~caller:service ~id:"service-wire" ~toml:normal_toml)))));
  let tool_refresh_toml =
    "[patch]\nname = \"Tool Refresh Wire\"\ndescription = \"read-only refresh\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c-refresh\"\n\
     from = \"tool:masc_transition.out.succeeded\"\n\
     to = \"addon:run1/wkbl.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  let r_refresh =
    run_save ~caller:worker ~id:"tool-refresh-wire" ~toml:tool_refresh_toml
  in
  Alcotest.(check string)
    "worker saves tool -> addon in.refresh patch" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r_refresh));
  let tool_addon_unauth_toml =
    "[patch]\nname = \"Tool Addon Wire\"\ndescription = \"6-module wiring\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c-refresh\"\n\
     from = \"tool:masc_transition.out.succeeded\"\n\
     to = \"addon:run1/wkbl.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-act\"\n\
     from = \"group:reviewers.out.task_submitted\"\n\
     to = \"addon:run1/wkbl.in.act:publish_card\"\nwake = \"at_tick\"\n\
     when = \"any\"\nexclude_actor = true\n\n\
     [[cables]]\nid = \"c-done\"\n\
     from = \"addon:run1/wkbl.out.action_completed:publish_card\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"carry\"\n\
     when = \"any\"\nexclude_actor = false\n"
  in
  let tool_addon_auth_toml =
    "[patch]\nname = \"Tool Addon Wire\"\ndescription = \"6-module wiring\"\n\
     enabled = true\noperator_authority = true\n\n\
     [[cables]]\nid = \"c-refresh\"\n\
     from = \"tool:masc_transition.out.succeeded\"\n\
     to = \"addon:run1/wkbl.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-act\"\n\
     from = \"group:reviewers.out.task_submitted\"\n\
     to = \"addon:run1/wkbl.in.act:publish_card\"\nwake = \"at_tick\"\n\
     when = \"any\"\nexclude_actor = true\n\n\
     [[cables]]\nid = \"c-done\"\n\
     from = \"addon:run1/wkbl.out.action_completed:publish_card\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"carry\"\n\
     when = \"any\"\nexclude_actor = false\n"
  in
  let r_worker_act_false =
    run_save ~caller:worker ~id:"tool-addon-wire" ~toml:tool_addon_unauth_toml
  in
  Alcotest.(check string)
    "worker blocked on in.act with operator_authority = false"
    "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_worker_act_false));
  let r_worker_act_true =
    run_save ~caller:worker ~id:"tool-addon-wire" ~toml:tool_addon_auth_toml
  in
  Alcotest.(check string)
    "worker blocked on in.act with operator_authority = true"
    "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_worker_act_true));
  let r_admin_act_false =
    run_save ~caller:admin ~id:"tool-addon-wire" ~toml:tool_addon_unauth_toml
  in
  Alcotest.(check string)
    "admin rejected on in.act without operator_authority = true"
    "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_admin_act_false));
  let r_admin_act_true =
    run_save ~caller:admin ~id:"tool-addon-wire" ~toml:tool_addon_auth_toml
  in
  Alcotest.(check string)
    "admin saves 6-module tool/addon in.act patch with operator_authority = true"
    "SavePatchSuccess"
    (gql_string (gql_member "__typename" r_admin_act_true));
  let r_worker_del_act = run_delete ~caller:worker ~id:"tool-addon-wire" in
  Alcotest.(check string)
    "worker blocked deleting operator in.act patch" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_worker_del_act));
  let r_admin_del_act = run_delete ~caller:admin ~id:"tool-addon-wire" in
  Alcotest.(check string)
    "admin deletes operator in.act patch" "DeletePatchSuccess"
    (gql_string (gql_member "__typename" r_admin_del_act));
  let tool_target_toml =
    "[patch]\nname = \"Illegal Tool Target\"\noperator_authority = false\n\n\
     [[cables]]\nid = \"c-bad\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"tool:masc_transition.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  let r_tool_target =
    run_save ~caller:admin ~id:"illegal-tool-target" ~toml:tool_target_toml
  in
  Alcotest.(check string)
    "output-only tool target rejected" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_tool_target));
  let bad_toml =
    "[patch]\nname = \"Bad\"\nextra_unknown = 42\n"
  in
  let r_bad = run_save ~caller:worker ~id:"bad-wire" ~toml:bad_toml in
  Alcotest.(check string)
    "unknown key rejected" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_bad));
  let op_only_toml =
    "[patch]\nname = \"Op Flag Only\"\ndescription = \"\"\n\
     enabled = true\noperator_authority = true\n"
  in
  let r_op_denied = run_save ~caller:worker ~id:"op-only" ~toml:op_only_toml in
  Alcotest.(check string)
    "worker blocked on operator_authority = true" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_op_denied));
  (* savePatch refuses a cable from an out jack no producer rings, such as
     tool:*.out.called. *)
  let dead_tool_called_toml =
    "[patch]\nname = \"Dead Tool Called\"\noperator_authority = false\n\n\
     [[cables]]\nid = \"c-called\"\nfrom = \"tool:masc_transition.out.called\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  let r_dead_tool =
    run_save ~caller:admin ~id:"dead-tool-called" ~toml:dead_tool_called_toml
  in
  Alcotest.(check string)
    "dead tool out.called cable fails validation" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_dead_tool));
  let r_admin = run_save ~caller:admin ~id:"op-guard" ~toml:op_only_toml in
  Alcotest.(check string)
    "admin allowed on operator_authority" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r_admin));
  Alcotest.(check (pair string bool))
    "the operator's patch reads as one the operator may edit"
    ("PatchbayOperatorPatch", true)
    (let authority = gql_member "authority" (gql_member "patch" r_admin) in
     ( gql_string (gql_member "__typename" authority),
       gql_bool (gql_member "editable" authority) ));
  let r_overwrite_denied =
    run_save ~caller:worker ~id:"op-guard" ~toml:normal_toml
  in
  Alcotest.(check string)
    "worker blocked overwriting operator patch" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_overwrite_denied));
  let r_del_denied = run_delete ~caller:worker ~id:"op-guard" in
  Alcotest.(check string)
    "worker blocked deleting operator patch" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_del_denied));
  let r_del_ok = run_delete ~caller:worker ~id:"worker-wire" in
  Alcotest.(check string)
    "worker deletes own normal patch" "DeletePatchSuccess"
    (gql_string (gql_member "__typename" r_del_ok));
  let r_del_missing = run_delete ~caller:worker ~id:"worker-wire" in
  Alcotest.(check string)
    "deleting absent patch returns PatchNotFound" "PatchNotFound"
    (gql_string (gql_member "__typename" r_del_missing));
  let r_del_invalid = run_delete ~caller:admin ~id:"../escape" in
  Alcotest.(check string)
    "invalid patch id rejected" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_del_invalid));
  let r_admin_del = run_delete ~caller:admin ~id:"op-guard" in
  Alcotest.(check string)
    "admin deletes operator patch" "DeletePatchSuccess"
    (gql_string (gql_member "__typename" r_admin_del))

(* A workspace whose path holds [component], so a test can see a host path
   that Printexc escapes (it writes a path with %S). *)
let with_workspace_under component f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let root = temp_dir () in
  let base_path = Filename.concat root component in
  Unix.mkdir base_path 0o755;
  Fun.protect
    ~finally:(fun () ->
      Graphql_api.invalidate_planning_cache ~base_path ();
      Graphql_api.invalidate_harness_health_cache ~base_path ();
      Graphql_api.invalidate_workspace_memory_cache ~base_path ();
      cleanup_dir root)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let text_holds ~needle text =
  let nl = String.length needle and tl = String.length text in
  let rec loop i =
    i + nl <= tl && (String.equal (String.sub text i nl) needle || loop (i + 1))
  in
  nl > 0 && loop 0

(* A path as Printexc writes it inside an exception: %S without the quotes. *)
let printexc_escaped path =
  let quoted = Printf.sprintf "%S" path in
  String.sub quoted 1 (String.length quoted - 2)

(* Every form of a host root a reason could carry: the root as built, its
   realpath, and each of those as Printexc writes it. *)
let host_path_forms ~base_path ~config_root =
  let real p = try Unix.realpath p with Unix.Unix_error _ -> p in
  List.concat_map
    (fun (label, path) ->
      [ (label, path); (label ^ " escaped", printexc_escaped path) ])
    [
      ("config_root", config_root);
      ("config_root realpath", real config_root);
      ("base_path", base_path);
      ("base_path realpath", real base_path);
    ]

let save_patch_answer ~config ~caller ~id ~toml =
  exec_ok ~config ~caller
    ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
    {|mutation SavePatch($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
          ... on PatchStorageFailure { reason }
        }
      }|}
  |> gql_member "data" |> gql_member "savePatch"

let delete_patch_answer ~config ~caller ~id =
  exec_ok ~config ~caller
    ~variables_json:(`Assoc [ ("id", `String id) ])
    {|mutation DeletePatch($id: String!) {
        deletePatch(id: $id) {
          __typename
          ... on PatchNotFound { id }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
          ... on PatchStorageFailure { reason }
        }
      }|}
  |> gql_member "data" |> gql_member "deletePatch"

(* The typename is checked by name: a query that only leaves
   PatchValidationFailure out would also pass on a server that has no
   PatchStorageFailure. *)
let check_answer ~label ~typename ~reason answer =
  Alcotest.(check string)
    (label ^ ": typename") typename
    (gql_string (gql_member "__typename" answer));
  Alcotest.(check string)
    (label ^ ": reason") reason
    (gql_string (gql_member "reason" answer))

let check_reason_hides ~label ~forms reason =
  List.iter
    (fun (form, path) ->
      Alcotest.(check bool)
        (Printf.sprintf "%s: reason omits host %s" label form)
        false
        (text_holds ~needle:path reason))
    forms

let probe_patch_toml ~name ~enabled ~cover =
  Printf.sprintf
    "[patch]\nname = %S\ndescription = \"\"\nenabled = %b\n\
     operator_authority = false\n%s\n\
     [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
    name enabled
    (match cover with None -> "" | Some c -> Printf.sprintf "cover = %S\n" c)

(* #58023: the server's disk fails at two steps, and a writer who is not the
   operator reads only the step and the patch id for each. The workspace path
   holds Korean letters, so Printexc writes it escaped, and both the raw and
   the escaped forms are looked for in the decoded reason.

   - Read: a directory sits where patches/io-probe.toml should be, so the
     stored file cannot be read. savePatch and deletePatch both stop there;
     the system error is written with %s.
   - Write: the patches directory takes no new files (mode 0555), so the
     save of a new patch reaches the atomic write and fails creating its
     temporary file. That error comes from Printexc, which writes the path
     with %S.

   The operator reads the same refusals with the system error. *)
let test_patchbay_save_patch_io_failure_is_not_validation_and_hides_host_paths
    () =
  with_workspace_under "\xec\xa0\x95\xec\x8b\x9d" @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let forms = host_path_forms ~base_path ~config_root in
  Alcotest.(check bool)
    "Printexc escapes this workspace path" false
    (String.equal (printexc_escaped base_path) base_path);
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let patches = Filename.concat config_root "patches" in
  (* Read step. *)
  Fs_compat.mkdir_p (Filename.concat patches "io-probe.toml");
  let probe_toml = probe_patch_toml ~name:"IO Probe" ~enabled:true ~cover:None in
  let worker_save =
    save_patch_answer ~config ~caller:worker ~id:"io-probe" ~toml:probe_toml
  in
  check_answer ~label:"worker savePatch over an unreadable stored patch"
    ~typename:"PatchStorageFailure"
    ~reason:
      "the server could not read the stored patch file, so patch 'io-probe' \
       was not saved"
    worker_save;
  check_reason_hides ~label:"worker savePatch" ~forms
    (gql_string (gql_member "reason" worker_save));
  let worker_delete = delete_patch_answer ~config ~caller:worker ~id:"io-probe" in
  check_answer ~label:"worker deletePatch of an unreadable stored patch"
    ~typename:"PatchStorageFailure"
    ~reason:
      "the server could not read the stored patch file, so patch 'io-probe' \
       was not deleted"
    worker_delete;
  check_reason_hides ~label:"worker deletePatch" ~forms
    (gql_string (gql_member "reason" worker_delete));
  let real_config_root =
    try Unix.realpath config_root with Unix.Unix_error _ -> config_root
  in
  List.iter
    (fun (label, answer) ->
      Alcotest.(check string)
        (label ^ " is PatchStorageFailure") "PatchStorageFailure"
        (gql_string (gql_member "__typename" answer));
      let reason = gql_string (gql_member "reason" answer) in
      Alcotest.(check bool)
        (label ^ " keeps the host config_root") true
        (text_holds ~needle:config_root reason
        || text_holds ~needle:real_config_root reason))
    [
      ( "operator savePatch over an unreadable stored patch",
        save_patch_answer ~config ~caller:admin ~id:"io-probe" ~toml:probe_toml
      );
      ( "operator deletePatch of an unreadable stored patch",
        delete_patch_answer ~config ~caller:admin ~id:"io-probe" );
    ];
  (* Write step. *)
  let write_toml = probe_patch_toml ~name:"IO Write" ~enabled:false ~cover:None in
  Unix.chmod patches 0o555;
  Fun.protect
    ~finally:(fun () -> try Unix.chmod patches 0o755 with Unix.Unix_error _ -> ())
    (fun () ->
      let worker_write =
        save_patch_answer ~config ~caller:worker ~id:"io-write" ~toml:write_toml
      in
      check_answer ~label:"worker savePatch into a read-only patches directory"
        ~typename:"PatchStorageFailure"
        ~reason:
          "the server could not write the patch file, so patch 'io-write' was \
           not saved"
        worker_write;
      check_reason_hides ~label:"worker savePatch write" ~forms
        (gql_string (gql_member "reason" worker_write));
      let admin_write =
        save_patch_answer ~config ~caller:admin ~id:"io-write" ~toml:write_toml
      in
      Alcotest.(check string)
        "operator savePatch into a read-only patches directory is \
         PatchStorageFailure"
        "PatchStorageFailure"
        (gql_string (gql_member "__typename" admin_write));
      let admin_reason = gql_string (gql_member "reason" admin_write) in
      Alcotest.(check bool)
        (Printf.sprintf
           "operator write reason carries the Printexc-escaped config_root: %s"
           admin_reason)
        true
        (text_holds ~needle:(printexc_escaped config_root) admin_reason
        || text_holds ~needle:(printexc_escaped real_config_root) admin_reason));
  Alcotest.(check bool)
    "io-write.toml is not written" false
    (Sys.file_exists (Filename.concat patches "io-write.toml"))

(* #58023: a stored patch that does not parse refuses a Keeper's save and
   delete. The parse error quotes the file's values, here a cover that names
   a host path, so the Keeper reads only the patch id. *)
let test_patchbay_keeper_refusal_over_unparsable_patch_quotes_no_stored_value
    () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let patches = Filename.concat config_root "patches" in
  Fs_compat.mkdir_p patches;
  let host_cover = "file://" ^ base_path ^ "/cover.png" in
  let stored_path = Filename.concat patches "io-cover.toml" in
  write_raw stored_path
    (probe_patch_toml ~name:"IO Cover" ~enabled:true ~cover:(Some host_cover));
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let forms =
    ("stored cover", host_cover) :: host_path_forms ~base_path ~config_root
  in
  let worker_save =
    save_patch_answer ~config ~caller:worker ~id:"io-cover"
      ~toml:(probe_patch_toml ~name:"IO Cover" ~enabled:true ~cover:None)
  in
  check_answer ~label:"worker savePatch over an unparsable stored patch"
    ~typename:"PatchAuthorityDenied"
    ~reason:
      "stored patch 'io-cover' does not parse, so only the Operator may \
       overwrite it"
    worker_save;
  check_reason_hides ~label:"worker savePatch" ~forms
    (gql_string (gql_member "reason" worker_save));
  let worker_delete = delete_patch_answer ~config ~caller:worker ~id:"io-cover" in
  check_answer ~label:"worker deletePatch of an unparsable stored patch"
    ~typename:"PatchAuthorityDenied"
    ~reason:
      "stored patch 'io-cover' does not parse, so only the Operator may \
       delete it"
    worker_delete;
  check_reason_hides ~label:"worker deletePatch" ~forms
    (gql_string (gql_member "reason" worker_delete));
  Alcotest.(check bool)
    "the stored patch is still on disk" true (Sys.file_exists stored_path)

let test_patchbay_available_addons_visibility () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let addons_dir = Filename.concat config_root "lane-addons" in
  Fs_compat.mkdir_p addons_dir;
  let package ~name ~world =
    let path = Filename.concat base_path (name ^ ".toml") in
    write_raw path
      (Printf.sprintf
         {|id = "gql-scope-pkg"
revision = "1"
title = "GraphQL Scope Fixture"
contributions = ["observe"]
image = "fixture/image"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
%s[world.outputs.report]
all_lanes = true
[world.outputs."report.v1"]
all_lanes = true
[world.outputs.all]
all_lanes = true
|}
         world);
    path
  in
  let manifest_path = package ~name:"package" ~world:"" in
  (* A package that keeps shared storage is the operator's alone to read. *)
  let storage_manifest_path =
    package ~name:"storage-package" ~world:"[world]\nshared_storage = true\n"
  in
  write_raw (Filename.concat addons_dir "shared.toml")
    (Printf.sprintf
       {|id = "shared-addon"
enabled = false
run_id = "r1"
manifest_path = %S
[binding]
sources = []
|}
       manifest_path);
  write_raw (Filename.concat addons_dir "alice.toml")
    (Printf.sprintf
       {|id = "alice-addon"
enabled = false
run_id = "r1"
manifest_path = %S
[binding]
sources = []
[[webhooks]]
id = "receive"
direction = "inbound"
protocol = "masc_v1"
identity = { kind = "keeper", keeper = "alice" }
output_id = "report"
secret_name = "signing"
|}
       manifest_path);
  write_raw (Filename.concat addons_dir "operator.toml")
    (Printf.sprintf
       {|id = "op-addon"
enabled = false
operator_authority = true
run_id = "r1"
manifest_path = %S
[binding]
sources = []
|}
       storage_manifest_path);
  let make_named_worker name =
    let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string name) in
    {
      (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.principal = Authz_types.Principal.Human user_id;
    }
  in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let alice = make_named_worker "alice" in
  let mallory = make_named_worker "mallory" in
  let query_for caller =
    exec_ok ~config ~caller "{ patchbay { availableAddons { installationId } } }"
    |> gql_member "data" |> gql_member "patchbay"
    |> gql_member "availableAddons" |> gql_list
    |> List.map (fun row -> gql_string (gql_member "installationId" row))
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "admin sees Shared, Keeper_only, and Operator_only declarations"
    [ "alice-addon"; "op-addon"; "shared-addon" ]
    (query_for admin);
  (* The package names three outputs. Only a jack the cable grammar accepts is
     offered: "report.v1" holds a '.', and "all" is the name of out.all. *)
  let shared_row =
    exec_ok ~config ~caller:admin
      "{ patchbay { availableAddons { installationId outputs inPorts outPorts } } }"
    |> gql_member "data" |> gql_member "patchbay"
    |> gql_member "availableAddons" |> gql_list
    |> List.find (fun row ->
           String.equal (gql_string (gql_member "installationId" row)) "shared-addon")
  in
  let strings field = List.map gql_string (gql_list (gql_member field shared_row)) in
  Alcotest.(check (list string))
    "every declared output is listed"
    [ "all"; "report"; "report.v1" ]
    (strings "outputs");
  Alcotest.(check (list string))
    "offered in jacks"
    [ "addon:r1/shared-addon.in.refresh" ]
    (strings "inPorts");
  Alcotest.(check (list string))
    "offered out jacks leave out what the grammar refuses"
    [ "addon:r1/shared-addon.out.report"; "addon:r1/shared-addon.out.all" ]
    (strings "outPorts");
  Alcotest.(check (list string))
    "keeper alice sees Shared and own Keeper_only declaration"
    [ "alice-addon"; "shared-addon" ]
    (query_for alice);
  Alcotest.(check (list string))
    "foreign keeper mallory sees only Shared declaration"
    [ "shared-addon" ]
    (query_for mallory)

(* A declaration directory the server cannot read is not "no add-on
   installed": the snapshot names it in [refusedAddons] for every reader. An
   invalid declaration file is named to the operator only, since another
   reader cannot be told which add-on it would have been. *)
let test_patchbay_refused_addons_name_an_unreadable_declaration_load () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let addons_dir = Masc.Lane_addon_config.directory ~config_root in
  let refused_for caller =
    exec_ok ~config ~caller "{ patchbay { refusedAddons { idOrFile reason } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "refusedAddons"
    |> gql_list
    |> List.map (fun row -> gql_string (gql_member "reason" row))
  in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  Alcotest.(check (list string))
    "no declaration directory refuses nothing" [] (refused_for admin);
  if Sys.file_exists addons_dir then Sys.rmdir addons_dir;
  Fs_compat.mkdir_p (Filename.dirname addons_dir);
  write_raw addons_dir "a file where the declaration directory goes";
  Alcotest.(check (list string))
    "the operator reads the unreadable directory" [ "io_error" ]
    (refused_for admin);
  Alcotest.(check (list string))
    "a worker reads the unreadable directory too" [ "io_error" ]
    (refused_for worker);
  Sys.remove addons_dir;
  Fs_compat.mkdir_p addons_dir;
  write_raw (Filename.concat addons_dir "broken.toml") "not = [a declaration";
  Alcotest.(check (list string))
    "the operator reads the invalid declaration" [ "invalid_schema" ]
    (refused_for admin);
  Alcotest.(check (list string))
    "a worker is not told about the invalid declaration" [] (refused_for worker)

(* Whether a jack can ring, as the rack reads it. A Gate a ringing cable
   triggers rings its out.fire, so the count-to-5 patch's
   [utility:still-counting.out.fire] is produced on the utility and on the
   cable that starts from it. An add-on's jack rings only for an add-on the
   server runs: present under its own run id, enabled, one the reader may
   see, and announcing the output or taking actions. Inside a patch an
   action completes only when a cable asks for it from a patch with operator
   authority: the same patch, or another one that is on. *)
let test_patchbay_produced_counts_utility_outputs_and_installed_addons () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let patches_dir = Patchbay_toml.patches_dir ~config_root in
  let addons_dir = Masc.Lane_addon_config.directory ~config_root in
  (* Jacks as the cable grammar prints them. Each add-on runs under the run
     id [run_of] gives its installation unless a cable names another. *)
  let module FC = Patchbay_first_class in
  let run_of installation_id = "run-" ^ installation_id in
  let addon_at ?run_id installation_id =
    FC.Mod_addon
      {
        run_id = Option.value run_id ~default:(run_of installation_id);
        installation_id;
      }
  in
  let out_of owner port = FC.out_jack_to_string { FC.owner; port } in
  let in_of target port = FC.in_jack_to_string { FC.target; port } in
  let inbox_of keeper = in_of (FC.Mod_keeper keeper) FC.In_keeper_inbox in
  let gate_slug =
    match FC.validate_slug "still-counting" with
    | Ok slug -> slug
    | Error reason -> Alcotest.fail reason
  in
  mkdir_p patches_dir;
  Fs_compat.mkdir_p addons_dir;
  (* [acting] announces [report], keeps the exact output [grade] to itself,
     names the action tool [lane_act] and exports [lookup]. [exporting]
     announces [report] and exports [lookup] with no action tool, so every
     act it is asked for is refused. *)
  let package ~id ~contributions ~world =
    Printf.sprintf
      {|id = %S
revision = "1"
title = "Produced Fixture"
contributions = [%s]
image = "fixture/image"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
%s|}
      id contributions world
  in
  write_raw
    (Filename.concat base_path "grade.json")
    {|{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}|};
  let acting_package ~name ~world =
    let path = Filename.concat base_path (name ^ ".toml") in
    write_raw path
    (package ~id:"acting-pkg" ~contributions:{|"observe", "act"|}
       ~world:
         (Printf.sprintf
            {|[world]
exact_protocol = %d
%s[world.outputs.report]
all_lanes = true
[world.exact_outputs.grade]
schema = "grade.json"
[world.actions]
tool = "lane_act"
[world.tools]
export = ["lookup"]
|}
            Masc.Lane_addon_types.exact_protocol world));
    path
  in
  let acting = acting_package ~name:"acting" ~world:"" in
  (* Who may read a declaration follows its package and binding: one whose
     package keeps shared storage reads as the operator's alone
     ([Lane_addon_runtime.declaration_desired_visibility]), and the runtime
     admits it only with operator_authority. [operator_authority] by itself
     hides nothing. *)
  let operator_only =
    acting_package ~name:"operator-only" ~world:"shared_storage = true\n"
  in
  let exporting = Filename.concat base_path "exporting.toml" in
  write_raw exporting
    (package ~id:"exporting-pkg" ~contributions:{|"observe"|}
       ~world:
         {|[world.outputs.report]
all_lanes = true
[world.tools]
export = ["lookup"]
|});
  let webhook_plugin = Filename.concat base_path "webhook-plugin.toml" in
  write_raw webhook_plugin
    (package ~id:"webhook-plugin" ~contributions:{|"observe"|}
       ~world:{|[world.tools]
export = ["publish", "lookup"]
|});
  (* Each declaration runs under its own run id. *)
  let declare ?(operator_authority = false) ?(webhook = false) ?(manifest_path = acting) ~id ~enabled ()
      =
    let binding = "[binding]\nsources = []\n" in
    let extension = if webhook then {|[[webhooks]]
id="external"
direction="outbound"
protocol="masc_v1"
identity={kind="installation"}
action_id="publish"
destination="https://receiver.example.test/events"
secret_name="signing"
|} else "" in
    write_raw
      (Filename.concat addons_dir (id ^ ".toml"))
      (Printf.sprintf
         {|id = %S
enabled = %b
operator_authority = %b
run_id = %S
manifest_path = %S
%s|}
         id enabled (operator_authority || webhook) (run_of id) manifest_path (binding ^ extension))
  in
  declare ~id:"reports" ~enabled:true ();
  declare ~id:"paused" ~enabled:false ();
  declare ~id:"guarded" ~enabled:true ~operator_authority:true ~manifest_path:operator_only ();
  declare ~id:"exporter" ~enabled:true ~manifest_path:exporting ();
  declare ~id:"webhook-plugin" ~enabled:true ~manifest_path:webhook_plugin ~webhook:true ();
  let cable ~id ~from ~to_ =
    Printf.sprintf
      "[[cables]]\nid = %S\nfrom = %S\nto = %S\nwake = \"now\"\n\
       when = \"any\"\nexclude_actor = false\n\n"
      id from to_
  in
  let patch_head ?(operator_authority = false) name =
    Printf.sprintf
      "[patch]\nname = %S\ndescription = \"\"\nenabled = true\n\
       operator_authority = %b\n\n"
      name operator_authority
  in
  write_raw
    (Filename.concat patches_dir "count-to-5.toml")
    (patch_head "Count to 5"
    ^ Printf.sprintf "[[utilities]]\nid = %S\nkind = \"gate\"\ngate = \"true\"\n\n"
        (FC.slug_to_string gate_slug)
    ^ cable ~id:"turn-to-gate" ~from:(out_of (FC.Mod_keeper "c") FC.Out_turn_closed)
        ~to_:(in_of (FC.Mod_utility gate_slug) FC.In_utility_trigger)
    ^ cable ~id:"gate-to-c" ~from:(out_of (FC.Mod_utility gate_slug) FC.Out_utility_fire)
        ~to_:(inbox_of "c"));
  write_raw
    (Filename.concat patches_dir "addon-outputs.toml")
    (patch_head "Add-on outputs"
    ^ cable ~id:"runs" ~from:(out_of (addon_at "reports") (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"exact" ~from:(out_of (addon_at "reports") (FC.Out_addon_output "grade"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"other-run"
        ~from:
          (out_of
             (addon_at ~run_id:(run_of "paused") "reports")
             (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"disabled"
        ~from:(out_of (addon_at "paused") (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"not-installed"
        ~from:(out_of (addon_at "missing") (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"operator-only"
        ~from:(out_of (addon_at "guarded") (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c"));
  (* An in.act cable needs operator authority. [asker] never hears anything
     here, so no cable closes a loop. *)
  write_raw
    (Filename.concat patches_dir "addon-actions.toml")
    (patch_head ~operator_authority:true "Add-on actions"
    ^ cable ~id:"ask-reports" ~from:(out_of (FC.Mod_keeper "asker") FC.Out_turn_closed)
        ~to_:(in_of (addon_at "reports") (FC.In_addon_act "publish"))
    ^ cable ~id:"completed"
        ~from:(out_of (addon_at "reports") (FC.Out_addon_action_completed "publish"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"completed-unasked"
        ~from:(out_of (addon_at "reports") (FC.Out_addon_action_completed "archive"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"ask-exporter" ~from:(out_of (FC.Mod_keeper "asker") FC.Out_turn_closed)
        ~to_:(in_of (addon_at "exporter") (FC.In_addon_act "lookup"))
    ^ cable ~id:"exporter-completed"
        ~from:(out_of (addon_at "exporter") (FC.Out_addon_action_completed "lookup"))
        ~to_:(inbox_of "c"));
  (* No cable of this patch asks for [publish]; the Add-on actions patch
     does, and the engine sends the completion to every patch it runs. *)
  write_raw
    (Filename.concat patches_dir "addon-listener.toml")
    (patch_head "Add-on listener"
    ^ cable ~id:"heard-elsewhere"
        ~from:(out_of (addon_at "reports") (FC.Out_addon_action_completed "publish"))
        ~to_:(inbox_of "c"));
  let snapshot_for caller =
    exec_ok ~config ~caller
      "{ patchbay { patches { id utilities { id outJacks { jack produced } } \
       cables { id fromJack fromJackProduced } } \
       availableAddons { installationId inPorts outJacks { jack produced } } } }"
    |> gql_member "data" |> gql_member "patchbay"
  in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let plugin = addon_at "webhook-plugin" in
  let plugin_patch = patch_head ~operator_authority:true "Declared plugin ports"
    ^ cable ~id:"to-plugin" ~from:(out_of (FC.Mod_keeper "asker") FC.Out_turn_closed)
        ~to_:(in_of plugin (FC.In_addon_act "publish"))
    ^ cable ~id:"plugin-ack" ~from:(out_of plugin (FC.Out_addon_action_completed "publish"))
        ~to_:(inbox_of "c") in
  let variables = `Assoc ["id",`String "webhook-plugin-patch";"toml",`String plugin_patch] in
  let draft = exec_ok ~config ~caller:admin ~variables_json:variables
    {|query($id: String!, $toml: String!) {
      patchbayDraft(patchId:$id,toml:$toml) { __typename ... on PatchbayDraftView { patch { id } } }
    }|} |> gql_member "data" |> gql_member "patchbayDraft" in
  Alcotest.(check string) "the editor accepts the exact host action"
    "PatchbayDraftView" (gql_string (gql_member "__typename" draft));
  let saved = exec_ok ~config ~caller:admin ~variables_json:variables
    {|mutation($id: String!, $toml: String!) {
      savePatch(id:$id,toml:$toml,createOnly:true) { __typename ... on SavePatchSuccess { patch { id } } }
    }|} |> gql_member "data" |> gql_member "savePatch" in
  Alcotest.(check string) "the authorized host cable saves through GraphQL"
    "SavePatchSuccess" (gql_string (gql_member "__typename" saved));
  let snap = snapshot_for admin in
  let patch_in snap id =
    match
      List.find_opt
        (fun row -> String.equal (gql_string (gql_member "id" row)) id)
        (gql_list (gql_member "patches" snap))
    with
    | Some row -> row
    | None -> Alcotest.failf "patch %s is not in the snapshot" id
  in
  let patch = patch_in snap in
  let jacks rows =
    List.map
      (fun row ->
        (gql_string (gql_member "jack" row), gql_bool (gql_member "produced" row)))
      rows
  in
  let cable_produced_in patch_row cable_id =
    match
      List.find_opt
        (fun row -> String.equal (gql_string (gql_member "id" row)) cable_id)
        (gql_list (gql_member "cables" patch_row))
    with
    | Some row -> gql_bool (gql_member "fromJackProduced" row)
    | None -> Alcotest.failf "cable %s is not in the patch" cable_id
  in
  let cable_produced patch_id = cable_produced_in (patch patch_id) in
  let still_counting =
    match gql_list (gql_member "utilities" (patch "count-to-5")) with
    | [ utility ] -> utility
    | utilities ->
        Alcotest.failf "count-to-5 has %d utilities" (List.length utilities)
  in
  Alcotest.(check (list (pair string bool)))
    "the Gate offers its out.fire as produced"
    [ ((out_of (FC.Mod_utility gate_slug) FC.Out_utility_fire), true) ]
    (jacks (gql_list (gql_member "outJacks" still_counting)));
  Alcotest.(check bool)
    "a cable from the Gate's out.fire is produced" true
    (cable_produced "count-to-5" "gate-to-c");
  Alcotest.(check bool)
    "a cable from a Keeper's turn_closed is produced" true
    (cable_produced "count-to-5" "turn-to-gate");
  List.iter
    (fun (label, patch_id, cable_id, want) ->
      Alcotest.(check bool) label want (cable_produced patch_id cable_id))
    [
      ("an output of an add-on the server runs is produced", "addon-outputs", "runs", true);
      ("an exact output is not announced, so not produced", "addon-outputs", "exact", false);
      ( "an installation named under another run id is not produced",
        "addon-outputs", "other-run", false );
      ("an output of a disabled add-on is not produced", "addon-outputs", "disabled", false);
      ( "an output of an add-on nobody installed is not produced",
        "addon-outputs", "not-installed", false );
      ( "the operator sees an operator-only add-on's output as produced",
        "addon-outputs", "operator-only", true );
      ( "an action a cable asks of an add-on with an action tool completes",
        "addon-actions", "completed", true );
      ( "an action no cable asks for does not complete",
        "addon-actions", "completed-unasked", false );
      ( "an action another running patch asks for completes here too",
        "addon-listener", "heard-elsewhere", true );
      ( "the stored explicit webhook port can signal its completion",
        "webhook-plugin-patch", "plugin-ack", true );
      ( "an add-on with no action tool or webhook completes no action",
        "addon-actions", "exporter-completed", false );
    ];
  let worker_snap = snapshot_for worker in
  Alcotest.(check bool)
    "a worker who cannot see that add-on reads its output as not produced"
    false
    (cable_produced_in (patch_in worker_snap "addon-outputs") "operator-only");
  Alcotest.(check bool)
    "the worker still reads an add-on everyone sees as produced" true
    (cable_produced_in (patch_in worker_snap "addon-outputs") "runs");
  let offered installation_id =
    match
      List.find_opt
        (fun row ->
          String.equal (gql_string (gql_member "installationId" row))
            installation_id)
        (gql_list (gql_member "availableAddons" snap))
    with
    | Some row -> jacks (gql_list (gql_member "outJacks" row))
    | None -> Alcotest.failf "add-on %s is not offered" installation_id
  in
  let plugin_row = List.find (fun row ->
    String.equal (gql_string (gql_member "installationId" row)) "webhook-plugin")
    (gql_list (gql_member "availableAddons" snap)) in
  Alcotest.(check (list string)) "only the host-bound export is an input in the editor"
    [in_of plugin FC.In_addon_refresh; in_of plugin (FC.In_addon_act "publish")]
    (List.map gql_string (gql_list (gql_member "inPorts" plugin_row)));
  (* The dashboard's card drop must use the same executable inputs as
     its individual jacks. Exported tools without a host binding are not
     offered as actions by an export-only package. *)
  let dock_card ?port installation =
    let answers = match port with None -> [] | Some key ->
      [`Assoc ["fieldId",`String "in_port";"text",`String key]] in
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc ["toml",`String plugin_patch;
        "target",`Assoc ["inCard",`String (FC.module_addr_to_string (addon_at installation))];
        "answers",`List answers])
      {|query($toml:String!, $target:PatchbayDockTargetInput!, $answers:[PatchbayDockAnswerInput!]!) {
        patchbayDock(patchId:"webhook-plugin-patch",toml:$toml,
          subject:{cableFromJack:"keeper:dock-source.out.turn_closed"},target:$target,answers:$answers) {
          __typename
          ... on PatchbayDockNeedsAnswers {
            questions { __typename ... on PatchbayDockSelectQuestion { fieldId options { key } } }
          }
          ... on PatchbayDocked { patch { cables { fromJack toJack } } }
        }
      }|} |> gql_member "data" |> gql_member "patchbayDock" in
  let options result =
    Alcotest.(check string) "the actual card drop asks for its input" "PatchbayDockNeedsAnswers"
      (gql_string (gql_member "__typename" result));
    gql_member "questions" result |> gql_list
    |> List.find (fun question -> gql_string_opt (gql_member "fieldId" question)=Some "in_port")
    |> gql_member "options" |> gql_list |> List.map (fun option -> gql_string (gql_member "key" option)) in
  Alcotest.(check (list string)) "card drop offers only refresh and the bound publish action"
    ["refresh";"act:publish"] (options (dock_card "webhook-plugin"));
  Alcotest.(check (list string)) "a package with its own action tool retains its advertised actions"
    ["refresh";"act:lane_act";"act:lookup"] (options (dock_card "reports"));
  List.iter (fun (port,target_port) ->
    let docked = dock_card ~port "webhook-plugin" in
    Alcotest.(check string) ("card intake accepts " ^ port) "PatchbayDocked"
      (gql_string (gql_member "__typename" docked));
    let cables = gql_member "patch" docked |> gql_member "cables" |> gql_list in
    Alcotest.(check bool) "the selected input is wired in the returned document" true
      (List.exists (fun cable -> gql_string (gql_member "fromJack" cable)="keeper:dock-source.out.turn_closed"
        && gql_string (gql_member "toJack" cable)=in_of plugin target_port) cables);
    Alcotest.(check bool) "the already stored publish cable is preserved" true
      (List.exists (fun cable -> gql_string (gql_member "fromJack" cable)=out_of (FC.Mod_keeper "asker") FC.Out_turn_closed
        && gql_string (gql_member "toJack" cable)=in_of plugin (FC.In_addon_act "publish")) cables))
    ["refresh",FC.In_addon_refresh;"act:publish",FC.In_addon_act "publish"];
  let offered_as installation_id rows =
    List.map
      (fun (port, want) -> (out_of (addon_at installation_id) port, want))
      rows
  in
  (* The jacks an add-on of the [acting] package offers, in the order the
     snapshot lists them, and whether each rings for [reports]. Outside a
     patch no cable asks for an action yet, so any action of an add-on with
     an action tool is offered as one that can complete. *)
  let acting_rows =
    [
      (FC.Out_addon_output "grade", false);
      (FC.Out_addon_output "report", true);
      (FC.Out_addon_action_completed "lane_act", true);
      (FC.Out_addon_action_completed "lookup", true);
      (FC.Out_all, true);
    ]
  in
  Alcotest.(check (list (pair string bool)))
    "the add-on the server runs offers its jacks as it announces and acts"
    (offered_as "reports" acting_rows)
    (offered "reports");
  Alcotest.(check (list (pair string bool)))
    "only the bound port of the export-only plugin can complete"
    (offered_as "webhook-plugin"
       [(FC.Out_addon_action_completed "lookup", false);
        (FC.Out_addon_action_completed "publish", true); (FC.Out_all, true)])
    (offered "webhook-plugin");
  Alcotest.(check (list (pair string bool)))
    "an add-on that only exports tools offers no action as completing"
    (offered_as "exporter"
       [
         (FC.Out_addon_output "report", true);
         (FC.Out_addon_action_completed "lookup", false);
         (FC.Out_all, true);
       ])
    (offered "exporter");
  Alcotest.(check (list (pair string bool)))
    "a disabled add-on offers its jacks as not produced"
    (offered_as "paused"
       (List.map (fun (port, (_ : bool)) -> (port, false)) acting_rows))
    (offered "paused");
  (* An unsaved draft answers from the same narrowed declarations as the
     snapshot, so the worker cannot learn through a draft that an add-on it
     cannot see is installed. *)
  let draft_produced caller =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc
           [
             ("patchId", `String "draft");
             ( "toml",
               `String
                 (patch_head "Draft"
                 ^ cable ~id:"guarded"
                     ~from:
                       (out_of (addon_at "guarded")
                          (FC.Out_addon_output "report"))
                     ~to_:(inbox_of "c")) );
           ])
      {|query($patchId: String!, $toml: String!) {
          patchbayDraft(patchId: $patchId, toml: $toml) {
            __typename
            ... on PatchbayDraftView { patch { id cables { id fromJack fromJackProduced } } }
            ... on PatchValidationFailure { reason }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbayDraft" |> gql_member "patch"
    |> fun patch_row -> cable_produced_in patch_row "guarded"
  in
  Alcotest.(check bool)
    "the operator's draft reads the operator-only add-on's output as produced"
    true (draft_produced admin);
  Alcotest.(check bool)
    "the worker's draft reads the same output as not produced" false
    (draft_produced worker)

(* The rack shows what an Add-on does from the package's own
   [interface.presentation] description; a package that writes none answers
   null, not an empty string. *)
let test_patchbay_available_addons_carry_package_description () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let addons_dir = Filename.concat config_root "lane-addons" in
  Fs_compat.mkdir_p addons_dir;
  let package ~id ~interface =
    Printf.sprintf
      {|id = %S
revision = "1"
title = "Description Fixture"
contributions = ["observe"]
image = "fixture/image"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
[world.outputs.report]
all_lanes = true
%s|}
      id interface
  in
  let described_manifest = Filename.concat base_path "described.toml" in
  write_raw described_manifest
    (package ~id:"gql-described-pkg"
       ~interface:
         {|[interface]
presentation = '''{"description":"Summarizes the run reports"}'''
|});
  let plain_manifest = Filename.concat base_path "plain.toml" in
  write_raw plain_manifest (package ~id:"gql-plain-pkg" ~interface:"");
  let declare ~id ~manifest_path =
    write_raw
      (Filename.concat addons_dir (id ^ ".toml"))
      (Printf.sprintf
         {|id = %S
enabled = false
run_id = "r1"
manifest_path = %S
[binding]
sources = []
|}
         id manifest_path)
  in
  declare ~id:"described-addon" ~manifest_path:described_manifest;
  declare ~id:"plain-addon" ~manifest_path:plain_manifest;
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let rows =
    exec_ok ~config ~caller:admin
      "{ patchbay { availableAddons { installationId description } } }"
    |> gql_member "data" |> gql_member "patchbay"
    |> gql_member "availableAddons" |> gql_list
    |> List.map (fun row ->
           ( gql_string (gql_member "installationId" row),
             gql_string_opt (gql_member "description" row) ))
  in
  Alcotest.(check (list (pair string (option string))))
    "the described package's text, null for the one that writes none"
    [
      ("described-addon", Some "Summarizes the run reports");
      ("plain-addon", None);
    ]
    rows

let test_patchbay_cross_patch_cycle_enforcement () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let make_named_worker name =
    let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string name) in
    {
      (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.principal = Authz_types.Principal.Human user_id;
    }
  in
  let alice = make_named_worker "alice" in
  let bob = make_named_worker "bob" in
  let has_substr ~needle text =
    let nlen = String.length needle and tlen = String.length text in
    let rec loop i =
      if i > tlen - nlen then false
      else if String.equal (String.sub text i nlen) needle then true
      else loop (i + 1)
    in
    nlen = 0 || (tlen >= nlen && loop 0)
  in
  let save_mut =
    {|mutation SavePatch($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on SavePatchSuccess { patch { id enabled } }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let run_save ~caller ~id ~toml =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      save_mut
    |> gql_member "data" |> gql_member "savePatch"
  in
  let p1_toml ~enabled =
    Printf.sprintf
      "[patch]\nname = \"P1\"\nenabled = %b\noperator_authority = false\n\n\
       [[cables]]\nid = \"ab\"\nfrom = \"addon:r/a.out.x\"\n\
       to = \"addon:r/b.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      enabled
  in
  let p2_toml ~enabled =
    Printf.sprintf
      "[patch]\nname = \"P2\"\nenabled = %b\noperator_authority = false\n\n\
       [[cables]]\nid = \"ba\"\nfrom = \"addon:r/b.out.y\"\n\
       to = \"addon:r/a.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      enabled
  in
  let p3_toml =
    "[patch]\nname = \"P3\"\nenabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"tk\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alice.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  (* 1. Keeper alice saves enabled p1 -> SavePatchSuccess *)
  let r1 = run_save ~caller:alice ~id:"p1" ~toml:(p1_toml ~enabled:true) in
  Alcotest.(check string)
    "alice saves enabled p1" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r1));
  (* 2. Keeper bob saves enabled p2 closing turnless cycle -> PatchValidationFailure naming 'p1' *)
  let r2 = run_save ~caller:bob ~id:"p2" ~toml:(p2_toml ~enabled:true) in
  Alcotest.(check string)
    "bob blocked saving cyclic enabled p2" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r2));
  Alcotest.(check bool)
    "p2 refusal mentions 'p1'" true
    (has_substr ~needle:"'p1'" (gql_string (gql_member "reason" r2)));
  (* 3. Keeper bob saves disabled p2 -> SavePatchSuccess (disabling skips union check) *)
  let r2_off = run_save ~caller:bob ~id:"p2" ~toml:(p2_toml ~enabled:false) in
  Alcotest.(check string)
    "bob saves disabled p2" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r2_off));
  (* 4. Keeper bob toggling p2 to enabled = true -> PatchValidationFailure naming 'p1' *)
  let r2_on = run_save ~caller:bob ~id:"p2" ~toml:(p2_toml ~enabled:true) in
  Alcotest.(check string)
    "bob blocked re-enabling cyclic p2" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r2_on));
  Alcotest.(check bool)
    "p2 re-enable refusal mentions 'p1'" true
    (has_substr ~needle:"'p1'" (gql_string (gql_member "reason" r2_on)));
  (* 5. Offline cyclic p1.toml + p2.toml quarantined in Query.patchbay.refusedPatches *)
  let r3 = run_save ~caller:alice ~id:"p3" ~toml:p3_toml in
  Alcotest.(check string)
    "alice saves unrelated p3" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r3));
  let patches_dir = Filename.concat config_root "patches" in
  write_raw (Filename.concat patches_dir "p2.toml") (p2_toml ~enabled:true);
  let snap =
    exec_ok ~config ~caller:alice
      "{ patchbay { patches { id } refusedPatches { idOrFile reason detail } } }"
    |> gql_member "data" |> gql_member "patchbay"
  in
  let active_ids =
    snap |> gql_member "patches" |> gql_list
    |> List.map (fun row -> gql_string (gql_member "id" row))
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "offline cycle leaves only p3 active" [ "p3" ] active_ids;
  let refused = snap |> gql_member "refusedPatches" |> gql_list in
  let find_refused id =
    List.find_opt
      (fun row -> String.equal (gql_string (gql_member "idOrFile" row)) id)
      refused
  in
  (match find_refused "p1" with
  | Some row ->
      Alcotest.(check string)
        "p1 reason is invalid_graph" "invalid_graph"
        (gql_string (gql_member "reason" row));
      Alcotest.(check bool)
        "p1 detail mentions 'p2'" true
        (has_substr ~needle:"'p2'" (gql_string (gql_member "detail" row)))
  | None -> Alcotest.fail "expected offline p1 in refusedPatches");
  (match find_refused "p2" with
  | Some row ->
      Alcotest.(check string)
        "p2 reason is invalid_graph" "invalid_graph"
        (gql_string (gql_member "reason" row));
      Alcotest.(check bool)
        "p2 detail mentions 'p1'" true
        (has_substr ~needle:"'p1'" (gql_string (gql_member "detail" row)))
  | None -> Alcotest.fail "expected offline p2 in refusedPatches");
  (* 6. Disabling quarantined p1 via savePatch breaks offline cycle and restores p2 *)
  let r1_off = run_save ~caller:alice ~id:"p1" ~toml:(p1_toml ~enabled:false) in
  Alcotest.(check string)
    "alice disables quarantined p1" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r1_off));
  let snap_after =
    exec_ok ~config ~caller:alice
      "{ patchbay { patches { id } refusedPatches { idOrFile } } }"
    |> gql_member "data" |> gql_member "patchbay"
  in
  let active_after =
    snap_after |> gql_member "patches" |> gql_list
    |> List.map (fun row -> gql_string (gql_member "id" row))
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "all patches restored after disabling p1" [ "p1"; "p2"; "p3" ] active_after;
  Alcotest.(check int)
    "no refusedPatches remain" 0
    (List.length (snap_after |> gql_member "refusedPatches" |> gql_list))

(* 16. Mutation.saveKeeperGroup / deleteKeeperGroup require CanAdmin and
       enforce GroupHasMembers reference protection. *)
let test_patchbay_keeper_group_mutations () =
  with_workspace @@ fun ~base_path ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  (* A group names only goals the Goal store holds (#58025). *)
  ignore (measurement_goal config ~id:"goal-1" ~condition:"First goal");
  ignore (measurement_goal config ~id:"goal-2" ~condition:"Second goal");
  let save_group_mut =
    {|mutation SaveGroup(
        $id: String!,
        $name: String!,
        $description: String!,
        $instructions: String!,
        $goals: [String!]!,
        $createOnly: Boolean
      ) {
        saveKeeperGroup(
          id: $id,
          name: $name,
          description: $description,
          instructions: $instructions,
          goals: $goals,
          createOnly: $createOnly
        ) {
          __typename
          ... on SaveKeeperGroupSuccess {
            group { id name description instructions goals }
          }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let delete_group_mut =
    {|mutation DeleteGroup($id: String!) {
        deleteKeeperGroup(id: $id) {
          __typename
          ... on DeleteKeeperGroupSuccess { id }
          ... on GroupHasMembers { id members }
          ... on KeeperGroupNotFound { id }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let group_vars =
    [ ("id", `String "builders")
    ; ("name", `String "Builders")
    ; ("description", `String "Feature builders")
    ; ("instructions", `String "Ship cleanly")
    ; ("goals", `List [ `String "goal-1"; `String "goal-2" ])
    ]
  in
  let vars = `Assoc group_vars in
  let denied = exec_ok ~config ~caller:worker ~variables_json:vars save_group_mut in
  Alcotest.(check bool)
    "worker denied saveKeeperGroup (requires CanAdmin)" true
    (List.length (gql_list (gql_member "errors" denied)) >= 1);
  let create () =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc (("createOnly", `Bool true) :: group_vars)) save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  let saved = create () in
  Alcotest.(check string)
    "admin saves group" "SaveKeeperGroupSuccess"
    (gql_string (gql_member "__typename" saved));
  Alcotest.(check string)
    "a second create cannot replace the group" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" (create ())));
  let edited =
    exec_ok ~config ~caller:admin ~variables_json:vars save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  Alcotest.(check string) "omitted createOnly allows an edit" "SaveKeeperGroupSuccess"
    (gql_string (gql_member "__typename" edited));
  let grp = gql_member "group" saved in
  Alcotest.(check string) "group id" "builders" (gql_string (gql_member "id" grp));
  Alcotest.(check (list string))
    "group goals" [ "goal-1"; "goal-2" ]
    (List.map gql_string (gql_list (gql_member "goals" grp)));
  let bad_group =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("id", `String "builders")
          ; ("name", `String "   ")
          ; ("description", `String "")
          ; ("instructions", `String "")
          ; ("goals", `List [])
          ])
      save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  Alcotest.(check string)
    "blank group name fails validation" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" bad_group));
  (* Add referencing keeper to trigger GroupHasMembers. *)
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  let keeper_path = Filename.concat keepers_dir "builder-1.toml" in
  write_raw keeper_path
    "[keeper]\nname = \"builder-1\"\ngroup = \"builders\"\ninstructions = \"ok\"\n";
  let conflict =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      delete_group_mut
    |> gql_member "data" |> gql_member "deleteKeeperGroup"
  in
  Alcotest.(check string)
    "delete blocked by referencing keeper" "GroupHasMembers"
    (gql_string (gql_member "__typename" conflict));
  Alcotest.(check (list string))
    "conflict members list" [ "builder-1" ]
    (List.map gql_string (gql_list (gql_member "members" conflict)));
  Unix.unlink keeper_path;
  let deleted =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      delete_group_mut
    |> gql_member "data" |> gql_member "deleteKeeperGroup"
  in
  Alcotest.(check string)
    "delete succeeds once unreferenced" "DeleteKeeperGroupSuccess"
    (gql_string (gql_member "__typename" deleted));
  let missing =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      delete_group_mut
    |> gql_member "data" |> gql_member "deleteKeeperGroup"
  in
  Alcotest.(check string)
    "second delete returns KeeperGroupNotFound" "KeeperGroupNotFound"
    (gql_string (gql_member "__typename" missing))

(* 16a. uploadCheckHarness and cancelCheckRun are the operator's. An upload
        lands in the config folder under its digest, where the check service
        reads it; a cancel needs a running check service. *)
let test_check_harness_and_cancel_mutations () =
  with_workspace @@ fun ~base_path ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let upload_mut =
    {|mutation Upload($content: String!) {
        uploadCheckHarness(contentBase64: $content) { sha256 bytes } }|}
  in
  let cancel_mut = {|mutation Cancel($runId: String!) { cancelCheckRun(runId: $runId) }|} in
  let upload ~caller content =
    exec_ok ~config ~caller ~variables_json:(`Assoc [ ("content", `String content) ]) upload_mut
  in
  let cancel ~caller =
    exec_ok ~config ~caller ~variables_json:(`Assoc [ ("runId", `String "run-x") ]) cancel_mut
  in
  let error_messages json =
    List.map (fun e -> gql_string (gql_member "message" e)) (gql_list (gql_member "errors" json))
  in
  let refused what json =
    Alcotest.(check bool) what true (error_messages json <> [])
  in
  (* A field missing from the permission table fails for every caller, so
     the worker's refusal must carry the code a CanAdmin denial gives. *)
  let forbidden what json =
    Alcotest.(check (list (option string))) what [ Some "FORBIDDEN" ]
      (List.map
         (fun e ->
           match gql_member "extensions" e with
           | `Null -> None
           | ext -> Some (gql_string (gql_member "code" ext)))
         (gql_list (gql_member "errors" json)))
  in
  let bundle = "HARNESS\000BYTES" in
  forbidden "a worker cannot upload a harness" (upload ~caller:worker (Base64.encode_string bundle));
  forbidden "a worker cannot cancel a check run" (cancel ~caller:worker);
  let uploaded =
    upload ~caller:admin (Base64.encode_string bundle)
    |> gql_member "data" |> gql_member "uploadCheckHarness"
  in
  let sha256 = gql_string (gql_member "sha256" uploaded) in
  Alcotest.(check int) "its size" (String.length bundle) (gql_int (gql_member "bytes" uploaded));
  (* A read refuses bytes that hash to another name, so reading the bundle
     back under the answered digest shows that the digest is its name. *)
  Alcotest.(check (option string)) "the check service reads it back by its digest" (Some bundle)
    (match
       Masc.Keeper_check_harness_store.read
         ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path) ~sha256
     with
     | Ok bytes -> bytes
     | Error error -> Alcotest.fail (Masc.Keeper_check_harness_store.read_error_to_string error));
  refused "text that is not base64 is refused" (upload ~caller:admin "not base64!");
  refused "an empty bundle is refused" (upload ~caller:admin "");
  Alcotest.(check bool) "no check service, no cancel" true
    (List.exists
       (fun message -> String.starts_with ~prefix:"check_runs_unavailable" message)
       (error_messages (cancel ~caller:admin)));
  Alcotest.(check string) "a group to read runs of" "SaveKeeperGroupSuccess"
    (exec_ok ~config ~caller:admin
       {|mutation { saveKeeperGroup(id: "page-desk", name: "Page desk", description: "",
           instructions: "", goals: [],
           checks: [{ name: "page", argv: ["sh", "harness/check.sh"], steps: ["render"] }]) { __typename } }|}
     |> gql_member "data" |> gql_member "saveKeeperGroup" |> gql_member "__typename"
     |> gql_string);
  let check_runs () =
    exec_ok ~config ~caller:admin
      {|{ patchbay { groups { id checkRuns {
          __typename
          ... on PatchbayCheckRunsUnavailable { reason }
          ... on PatchbayCheckRunsListing {
            unreadableRows
            endVerified
            runs { id status {
              __typename
              ... on PatchbayCheckRunRunning { stopRequestedBy }
              ... on PatchbayCheckRunEnded { endedAt ending failedSteps progress sentence } } } } } } } }|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups" |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "page-desk")
    |> gql_member "checkRuns"
  in
  let unavailable = check_runs () in
  Alcotest.(check string) "no check service, no runs to read" "PatchbayCheckRunsUnavailable"
    (gql_string (gql_member "__typename" unavailable));
  Alcotest.(check string) "it says why" Masc.Keeper_check_run_service.not_installed
    (gql_string (gql_member "reason" unavailable));
  (* The server installs the service once per process; this test is the
     only one here that does. *)
  let service =
    match
      Masc.Keeper_check_run_service.boot ~base_path ~on_change:ignore
        ~publish_end:(fun ~happened_at:(_ : float) (_ : Patchbay_producer.check_finish) -> Ok ())
    with
    | Ok service -> service
    | Error `Already_installed -> Alcotest.fail "a check service was already installed"
  in
  Alcotest.(check string) "a run no one started" "UNKNOWN_RUN"
    (gql_string (cancel ~caller:admin |> gql_member "data" |> gql_member "cancelCheckRun"));
  let record = Masc.Keeper_check_run_service.record service in
  let channel =
    match Keeper_continuation_channel.dashboard ~thread_id:"thread-1" with
    | Ok channel -> channel
    | Error error -> Alcotest.fail error
  in
  let written = function Ok () -> () | Error error -> Alcotest.fail error in
  let slug raw =
    match Patchbay_first_class.validate_slug raw with
    | Ok slug -> slug
    | Error reason -> Alcotest.fail reason
  in
  let page = "<h1>hi</h1>" in
  let deliverable_sha256 =
    match Masc.Keeper_check_deliverable.pack [ "index.html", page ] with
    | Ok archive -> Agent_core_sha256.(digest_string archive |> to_hex)
    | Error error -> Alcotest.fail (Masc.Keeper_check_deliverable.error_to_string error)
  in
  let register ~group started_at =
    let run_id = Masc.Keeper_check_box_run.fresh_run_id () in
    written
      (Masc.Keeper_check_run_record.register record ~run_id ~started_at
         { keeper = "keeper-a"
         ; group = slug group
         ; check = slug "page"
         ; definition_sha256 = String.make 64 'b'
         ; runner = "web-checker"
         ; place = { host = "checker.example"; user = "masc"; port = 22; run_root = "/srv/run" }
         ; timeout_sec = 10
         ; task = "task-1"
         ; artifacts = [ "index.html" ]
         ; deliverable_sha256
         ; channel
         });
    Masc.Keeper_check_box_run.run_id_to_string run_id
  in
  let ended = register ~group:"page-desk" 2. in
  written
    (Masc.Keeper_check_run_record.complete record ~run_id:ended
       (fun (_ : Masc.Keeper_check_run_record.completion option) ->
         { ended_at = 3.
         ; outcome =
             Judged
               { verdict =
                   Failed { steps = Failure_progress_laws.Items ("render", []); progress = First }
               ; status = Unix.WEXITED 1
               }
         ; cleanup = Removed
         ; notice = Queued
         ; signal = Routed
         }));
  let running = register ~group:"page-desk" 4. in
  let (_ : string) = register ~group:"other-desk" 5. in
  let listing = check_runs () in
  Alcotest.(check string) "the runs are read" "PatchbayCheckRunsListing"
    (gql_string (gql_member "__typename" listing));
  Alcotest.(check int) "every row read" 0 (gql_int (gql_member "unreadableRows" listing));
  Alcotest.(check bool) "to the end of the record" true (gql_bool (gql_member "endVerified" listing));
  let runs = gql_list (gql_member "runs" listing) in
  Alcotest.(check (list string)) "the group's runs, newest first" [ running; ended ]
    (List.map (fun run -> gql_string (gql_member "id" run)) runs);
  let status id =
    gql_member "status" (List.find (fun run -> gql_string (gql_member "id" run) = id) runs)
  in
  Alcotest.(check string) "a running run" "PatchbayCheckRunRunning"
    (gql_string (gql_member "__typename" (status running)));
  Alcotest.(check bool) "that no one asked to stop" true
    (gql_member "stopRequestedBy" (status running) = `Null);
  Alcotest.(check string) "an ended run" "PatchbayCheckRunEnded"
    (gql_string (gql_member "__typename" (status ended)));
  Alcotest.(check string) "its ending" "FAILED" (gql_string (gql_member "ending" (status ended)));
  Alcotest.(check (float 0.)) "when it ended" 3.
    (match gql_member "endedAt" (status ended) with
     | `Float f -> f
     | `Int n -> float_of_int n
     | other -> Alcotest.failf "expected a number, got %s" (Yojson.Safe.to_string other));
  Alcotest.(check (list string)) "its failed steps" [ "render" ]
    (List.map gql_string (gql_list (gql_member "failedSteps" (status ended))));
  Alcotest.(check string) "its progress" "FIRST"
    (gql_string (gql_member "progress" (status ended)));
  Alcotest.(check bool) "the sentence its Keeper reads" true
    (String.ends_with ~suffix:"failed at render."
       (gql_string (gql_member "sentence" (status ended))));
  written
    (Masc.Keeper_check_run_record.complete record ~run_id:running
       (fun (_ : Masc.Keeper_check_run_record.completion option) ->
         { ended_at = 6.
         ; outcome =
             Judged
               { verdict =
                   Stopped
                     (Not_shrinking
                        { previous = Failure_progress_laws.Items ("render", [])
                        ; current = Failure_progress_laws.Items ("schema", [ "render" ])
                        })
               ; status = Unix.WEXITED 1
               }
         ; cleanup = Removed
         ; notice = Queued
         ; signal = Routed
         }));
  (match gql_list (gql_member "runs" (check_runs ())) with
  | [ run ] ->
      Alcotest.(check string) "the check's last ended run" running
        (gql_string (gql_member "id" run));
      let status = gql_member "status" run in
      Alcotest.(check string) "a failure that did not shrink" "STOPPED"
        (gql_string (gql_member "ending" status));
      Alcotest.(check (list string)) "the steps it failed at, not the earlier ones"
        [ "schema"; "render" ]
        (List.map gql_string (gql_list (gql_member "failedSteps" status)));
      Alcotest.(check string) "its progress" "NOT_SHRINKING"
        (gql_string (gql_member "progress" status))
  | runs -> Alcotest.failf "expected one run, got %d" (List.length runs));
  (* Submissions that name the run. It saw [index.html]. *)
  Masc_test_deps.declare_fixture_keeper ~base_path
    ~sandbox_profile:(Some Masc.Keeper_types_profile.Docker) ~sandbox_image:"base" "keeper-a";
  let task =
    let id =
      match
        Workspace.add_task_with_result config ~title:"the page" ~priority:2 ~description:""
      with
      | Ok created -> created.Workspace.task_id
      | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error)
    in
    List.find
      (fun (task : Masc_domain.task) -> String.equal task.id id)
      (Workspace.get_tasks_safe config)
  in
  let submitted verification_id artifacts =
    written
      (Masc.Verification_protocol.create_submit_request ~config ~task ~assignee:"keeper-a"
         ~verification_id
         ~claim:
           (Masc_domain.Completion_evidence { evidence_refs = ("check:" ^ ended) :: artifacts }));
    let items =
      exec_ok ~config ~caller:admin
        (Printf.sprintf
           {|{ verificationEvidence(taskId: "%s", verificationId: "%s") { access {
                __typename
                ... on VerificationEvidenceAvailable { items {
                  __typename
                  ... on VerificationEvidenceCheck {
                    reference run submittedFiles uncheckedFiles
                    uncomparedFile { reference reason } } } } } } }|}
           task.id verification_id)
      |> gql_member "data" |> gql_member "verificationEvidence" |> gql_member "access"
      |> gql_member "items" |> gql_list
    in
    match
      List.filter
        (fun item ->
          String.equal (gql_string (gql_member "__typename" item)) "VerificationEvidenceCheck")
        items
    with
    | [ item ] -> item
    | found -> Alcotest.failf "expected one check run, got %d" (List.length found)
  in
  let unchecked item = List.map gql_string (gql_list (gql_member "uncheckedFiles" item)) in
  let without_the_file = submitted "vrf-1" [ "artifact:index.html" ] in
  Alcotest.(check string) "the run the submission names" ("check:" ^ ended)
    (gql_string (gql_member "reference" without_the_file));
  Alcotest.(check string) "its record, as a JSON object" ended
    (Yojson.Safe.from_string (gql_string (gql_member "run" without_the_file))
     |> gql_member "run_id" |> gql_string);
  Alcotest.(check string) "the producer has no such file: not known to be the same" "NOT_COMPARED"
    (gql_string (gql_member "submittedFiles" without_the_file));
  let uncompared = gql_member "uncomparedFile" without_the_file in
  Alcotest.(check (pair string string)) "the file that left it open"
    ("artifact:index.html", "missing")
    ( gql_string (gql_member "reference" uncompared)
    , gql_string (gql_member "reason" uncompared) );
  Alcotest.(check (list string)) "no other file is named" [] (unchecked without_the_file);
  let producer_root =
    match Masc.Verification_producer.resolve ~config ~producer:"keeper-a" with
    | Ok (Masc.Verification_producer.Host (host, _)) ->
        Workspace_verification_store.bound_host_root host
    | Ok (Masc.Verification_producer.Endpoint _) ->
        Alcotest.fail "a Docker Keeper's files are on the host"
    | Error error -> Alcotest.fail error
  in
  Fs_compat.mkdir_p producer_root;
  List.iter
    (fun (name, content) -> Fs_compat.save_file (Filename.concat producer_root name) content)
    [ "index.html", page; "notes.txt", "what changed" ];
  let with_another = submitted "vrf-2" [ "artifact:index.html"; "artifact:notes.txt" ] in
  Alcotest.(check string) "the file the run saw, and one it did not" "PARTLY_CHECKED"
    (gql_string (gql_member "submittedFiles" with_another));
  Alcotest.(check (list string)) "the file it did not see" [ "artifact:notes.txt" ]
    (unchecked with_another);
  Alcotest.(check bool) "no file is left uncompared" true
    (gql_member "uncomparedFile" with_another = `Null)

(* 16b. RFC keeper-group-is-a-config-file-that-names-its-goals D4: saving a
        group refuses a goal id the Goal store does not hold. A refused save
        leaves the stored group as it was, so the rack never shows the
        unknown id as one of the group's goals (#58025). *)
let test_patchbay_save_keeper_group_refuses_unknown_goal () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let known = measurement_goal config ~id:"goal-known" ~condition:"Ship it" in
  let save_group_mut =
    {|mutation SaveGroup($id: String!, $name: String!, $description: String!,
                         $instructions: String!, $goals: [String!]!) {
        saveKeeperGroup(id: $id, name: $name, description: $description,
                        instructions: $instructions, goals: $goals) {
          __typename
          ... on SaveKeeperGroupSuccess { group { id goals } }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let save ?(id = "builders") goals =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("id", `String id)
          ; ("name", `String "Builders")
          ; ("description", `String "")
          ; ("instructions", `String "")
          ; ("goals", `List (List.map (fun g -> `String g) goals))
          ])
      save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  let accepted = save [ known.id ] in
  Alcotest.(check string)
    "a goal the store holds is accepted" "SaveKeeperGroupSuccess"
    (gql_string (gql_member "__typename" accepted));
  let refused = save [ known.id; "goal-does-not-exist" ] in
  Alcotest.(check string)
    "a goal id the store does not hold is refused"
    "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" refused));
  let stored_goals =
    exec_ok ~config ~caller:admin "{ patchbay { groups { id goals } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups"
    |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "builders")
    |> gql_member "goals" |> gql_list |> List.map gql_string
  in
  Alcotest.(check (list string))
    "the refused save leaves the stored goals unchanged" [ known.id ]
    stored_goals;
  (* A Goal store that cannot be read refuses the save, because nothing then
     shows the ids exist. A save that names no goal does not read it. *)
  write_raw (Goal_store.goals_path config) "{not valid json";
  let unverifiable = save [ known.id ] in
  Alcotest.(check string)
    "an unreadable Goal store refuses a save that names a goal"
    "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" unverifiable));
  let empty = save ~id:"empty-group" [] in
  Alcotest.(check string)
    "a save that names no goal does not read the Goal store"
    "SaveKeeperGroupSuccess"
    (gql_string (gql_member "__typename" empty))

(* 16c. RFC a-production-template-brings-qualified-desks-and-typed-checks D2:
        a group names the identity services a member should be connected to.
        A declared id is stored, an undeclared one is refused, a save that
        passes no list keeps the stored one, and [] clears it. *)
let test_patchbay_save_keeper_group_requires_identities () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_group_mut =
    {|mutation SaveGroup($id: String!, $name: String!, $description: String!,
                         $instructions: String!, $goals: [String!]!,
                         $requiredIdentities: [String!]) {
        saveKeeperGroup(id: $id, name: $name, description: $description,
                        instructions: $instructions, goals: $goals,
                        requiredIdentities: $requiredIdentities) {
          __typename
          ... on SaveKeeperGroupSuccess { group { id requiredIdentities } }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let save ?(name = "Publish") requires =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("id", `String "publish")
          ; ("name", `String name)
          ; ("description", `String "")
          ; ("instructions", `String "")
          ; ("goals", `List [])
          ; ( "requiredIdentities",
              match requires with
              | None -> `Null
              | Some ids -> `List (List.map (fun id -> `String id) ids) )
          ])
      save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  let stored () =
    exec_ok ~config ~caller:admin "{ patchbay { groups { id requiredIdentities } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups"
    |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "publish")
    |> gql_member "requiredIdentities" |> gql_list |> List.map gql_string
  in
  let typename result = gql_string (gql_member "__typename" result) in
  Alcotest.(check string)
    "declared services are accepted" "SaveKeeperGroupSuccess"
    (typename (save (Some [ "cloudflare"; "github" ])));
  Alcotest.(check (list string))
    "the group reads back what it asks for" [ "cloudflare"; "github" ] (stored ());
  let refused = save (Some [ "cloudflare"; "no-such-service" ]) in
  Alcotest.(check string)
    "an undeclared service id is refused" "KeeperGroupValidationFailure"
    (typename refused);
  Alcotest.(check string)
    "the refusal names the undeclared id"
    "[requires].identity names services that are not declared: no-such-service"
    (gql_string (gql_member "reason" refused));
  Alcotest.(check (list string))
    "the refused save leaves the stored list unchanged" [ "cloudflare"; "github" ]
    (stored ());
  Alcotest.(check string)
    "a save that passes no list is accepted" "SaveKeeperGroupSuccess"
    (typename (save ~name:"Publish renamed" None));
  Alcotest.(check (list string))
    "a save that passes no list keeps the stored one" [ "cloudflare"; "github" ]
    (stored ());
  Alcotest.(check string)
    "an empty list is accepted" "SaveKeeperGroupSuccess" (typename (save (Some [])));
  Alcotest.(check (list string)) "an empty list clears it" [] (stored ())

(* 16d. RFC a-production-template-brings-qualified-desks-and-typed-checks D3:
        a group's named checks are stored as [check.<name>] tables. A save
        that passes no list keeps them, so an edit of the instructions does
        not erase them; [] clears them; a definition the group file rule
        refuses is refused here too. *)
let test_patchbay_save_keeper_group_checks () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_group_mut =
    {|mutation SaveGroup($id: String!, $name: String!, $description: String!,
                         $instructions: String!, $goals: [String!]!,
                         $checks: [PatchbayGroupCheckInput!]) {
        saveKeeperGroup(id: $id, name: $name, description: $description,
                        instructions: $instructions, goals: $goals,
                        checks: $checks) {
          __typename
          ... on SaveKeeperGroupSuccess { group { id checks { name } } }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let harness = String.make 64 'b' in
  let check ?(name = "page") ?(steps = [ "schema"; "render" ]) ?(runner = Some "web-checker")
      ?(harness = Some harness) ?(timeout = Some 600) () =
    let optional = function Some v -> `String v | None -> `Null in
    `Assoc
      [ ("name", `String name)
      ; ("runner", optional runner)
      ; ("harnessSha256", optional harness)
      ; ("timeoutSec", match timeout with Some s -> `Int s | None -> `Null)
      ; ("argv", `List [ `String "sh"; `String "harness/check.sh" ])
      ; ("steps", `List (List.map (fun s -> `String s) steps))
      ]
  in
  let save ?(instructions = "") checks =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("id", `String "page-desk")
          ; ("name", `String "Page desk")
          ; ("description", `String "")
          ; ("instructions", `String instructions)
          ; ("goals", `List [])
          ; ("checks", match checks with None -> `Null | Some l -> `List l)
          ])
      save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  let optional_string = function `Null -> None | value -> Some (gql_string value) in
  let stored () =
    exec_ok ~config ~caller:admin
      "{ patchbay { groups { id checks { name runner harnessSha256 timeoutSec argv steps } } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups"
    |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "page-desk")
    |> gql_member "checks" |> gql_list
    |> List.map (fun c ->
           ( gql_string (gql_member "name" c),
             ( optional_string (gql_member "runner" c),
               ( optional_string (gql_member "harnessSha256" c),
                 ( (match gql_member "timeoutSec" c with
                    | `Null -> None
                    | seconds -> Some (gql_int seconds)),
                   ( List.map gql_string (gql_list (gql_member "argv" c)),
                     List.map gql_string (gql_list (gql_member "steps" c)) ) ) ) ) ))
  in
  let definitions =
    Alcotest.(
      list
        (pair string
           (pair (option string)
              (pair (option string)
                 (pair (option int) (pair (list string) (list string)))))))
  in
  let page =
    ( "page",
      ( Some "web-checker",
        (Some harness, (Some 600, ([ "sh"; "harness/check.sh" ], [ "schema"; "render" ]))) ) )
  in
  let links =
    ("links", (None, (None, (None, ([ "sh"; "harness/check.sh" ], [ "links" ])))))
  in
  let typename result = gql_string (gql_member "__typename" result) in
  Alcotest.(check string)
    "two definitions are accepted" "SaveKeeperGroupSuccess"
    (typename
       (save
          (Some
             [ check ();
               check ~name:"links" ~steps:[ "links" ] ~runner:None ~harness:None ~timeout:None ()
             ])));
  Alcotest.check definitions
    "the group reads back both in order, the one with no box, harness or limit as null"
    [ page; links ]
    (stored ());
  let refused = save (Some [ check ~steps:[] () ]) in
  Alcotest.(check string)
    "a definition with no steps is refused" "KeeperGroupValidationFailure"
    (typename refused);
  Alcotest.(check string)
    "the refusal names the table" "[check.page].steps must name at least one step"
    (gql_string (gql_member "reason" refused));
  Alcotest.(check string)
    "a zero time limit is refused" "[check.page].timeout_sec must be at least 1 second, got 0"
    (gql_string (gql_member "reason" (save (Some [ check ~timeout:(Some 0) () ]))));
  Alcotest.(check string)
    "a check named twice is refused" "[check.page] is defined twice"
    (gql_string (gql_member "reason" (save (Some [ check (); check () ]))));
  Alcotest.check definitions "the refused saves leave the stored checks" [ page; links ]
    (stored ());
  Alcotest.(check string)
    "an edit that passes no checks is accepted" "SaveKeeperGroupSuccess"
    (typename (save ~instructions:"Check before you submit." None));
  Alcotest.check definitions "an edit that passes no checks keeps them" [ page; links ]
    (stored ());
  Alcotest.(check string)
    "an empty list is accepted" "SaveKeeperGroupSuccess" (typename (save (Some [])));
  Alcotest.check definitions "an empty list clears them" [] (stored ());
  (* The two saves edit different lists. In either order both edits hold. *)
  let ask_for_identity () =
    exec_ok ~config ~caller:admin
      {|mutation {
          saveKeeperGroup(id: "page-desk", name: "Page desk", description: "",
                          instructions: "", goals: [], requiredIdentities: ["github"]) {
            __typename
          }
        }|}
    |> gql_member "data" |> gql_member "saveKeeperGroup" |> typename
  in
  let set_check () = typename (save (Some [ check () ])) in
  let asked, checked = Eio.Fiber.pair ask_for_identity set_check in
  Alcotest.(check string) "identities saved" "SaveKeeperGroupSuccess" asked;
  Alcotest.(check string) "checks saved" "SaveKeeperGroupSuccess" checked;
  Alcotest.check definitions "the edit of identities kept the checks" [ page ] (stored ());
  let identities =
    exec_ok ~config ~caller:admin "{ patchbay { groups { id requiredIdentities } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups"
    |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "page-desk")
    |> gql_member "requiredIdentities" |> gql_list |> List.map gql_string
  in
  Alcotest.(check (list string))
    "the edit of checks kept the identities" [ "github" ] identities

(* 17. Patchbay field_permissions, RBAC narrowing, and GET mutation rejection. *)
let test_patchbay_rbac_and_get_mutation_rejection () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let has_perm parent field perm =
    List.exists
      (fun (p, f, pr) ->
         p = parent && f = field && pr = Graphql_api.Holds perm)
      Graphql_api.field_permissions
  in
  Alcotest.(check bool)
    "field_permissions declares patchbay query and mutations" true
    (has_perm "Query" "patchbay" Masc_domain.CanReadState
     && has_perm "Mutation" "savePatch" Masc_domain.CanBroadcast
     && has_perm "Mutation" "deletePatch" Masc_domain.CanBroadcast
     && has_perm "Mutation" "saveKeeperGroup" Masc_domain.CanAdmin
     && has_perm "Mutation" "deleteKeeperGroup" Masc_domain.CanAdmin
     && has_perm "Mutation" "setKeeperGroup" Masc_domain.CanAdmin
     && has_perm "Mutation" "generateLaneCover" Masc_domain.CanAdmin);
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-read-only-patchbay")
  in
  let read_only_worker =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "read-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanReadState ];
           })
      ()
  in
  let player = { read_only_worker with Auth_gate.role = Masc_domain.Player; narrowing = Auth.Unnarrowed } in
  let denied_read =
    exec_ok ~config ~caller:player "{ patchbay { groups { id } } }"
  in
  Alcotest.(check bool)
    "player denied Query.patchbay" true
    (List.length (gql_list (gql_member "errors" denied_read)) >= 1);
  let denied_write =
    exec_ok ~config ~caller:read_only_worker
      {|mutation { deletePatch(id: "x") { __typename } }|}
  in
  Alcotest.(check bool)
    "read-only narrowed worker denied Mutation.deletePatch" true
    (List.length (gql_list (gql_member "errors" denied_write)) >= 1);
  let get_mut =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false
      ~query:{|mutation { savePatch(id: "x", toml: "") { __typename } }|} ()
  in
  Alcotest.(check bool)
    "GET rejects Mutation.savePatch with Bad_request" true
    (get_mut.status = `Bad_request);
  let unknown_mut =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:true
      ~query:"mutation { bogusMutation { __typename } }" ()
  in
  Alcotest.(check bool)
    "unknown Mutation field rejected pre-execution" true
    (unknown_mut.status = `Bad_request)

let gql_float_opt = function
  | `Null -> None
  | `Float f -> Some f
  | `Int n -> Some (float_of_int n)
  | other ->
      Alcotest.failf "expected JSON float/int/null, got %s"
        (Yojson.Safe.to_string other)

(* Query.patchbay shows why the Goal ledger producer does not read on: null
   while it reads, a ledger it could not read, a pass that raised, or that
   its file cannot be read. *)
let test_patchbay_goal_producer_hold () =
  with_workspace @@ fun ~base_path ~config ->
  let path =
    Masc.Patchbay_runtime.goal_producer_file_path
      ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path)
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  let hold () =
    exec_ok ~config ~allow_mutations:false
      {|{ patchbay { goalProducerHold { __typename
          ... on PatchbayGoalProducerLedgerUnreadable { detail since }
          ... on PatchbayGoalProducerPassRaised { detail since }
          ... on PatchbayGoalProducerFileUnreadable { detail } } } }|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "goalProducerHold"
  in
  (match hold () with
   | `Null -> ()
   | other -> Alcotest.failf "expected null without a file, got %s" (Yojson.Safe.to_string other));
  write_raw path
    {|{"cursor":{"kind":"start_of_file"},"goals":{},"held":null}|};
  (match hold () with
   | `Null -> ()
   | other -> Alcotest.failf "expected null while reading, got %s" (Yojson.Safe.to_string other));
  List.iter
    (fun (kind, typename) ->
      write_raw path
        (Printf.sprintf
           {|{"cursor":{"kind":"start_of_file"},"goals":{},"held":{"kind":"%s","detail":"why","since":1700000001.0}}|}
           kind);
      let stop = hold () in
      Alcotest.(check string) kind typename (gql_string (gql_member "__typename" stop));
      Alcotest.(check string) (kind ^ " detail") "why" (gql_string (gql_member "detail" stop));
      Alcotest.(check (option (float 0.))) (kind ^ " since") (Some 1700000001.0)
        (gql_float_opt (gql_member "since" stop)))
    [ ("ledger_unreadable", "PatchbayGoalProducerLedgerUnreadable")
    ; ("pass_raised", "PatchbayGoalProducerPassRaised") ];
  write_raw path "not json";
  let unreadable = hold () in
  Alcotest.(check string) "an unreadable file" "PatchbayGoalProducerFileUnreadable"
    (gql_string (gql_member "__typename" unreadable));
  Alcotest.(check bool) "with why" true
    (Option.is_some (gql_string_opt (gql_member "detail" unreadable)))

(* 18. PatchbaySnapshot.configuredKeeperNames and Mutation.setKeeperGroup
       (assign, unassign, missing group/profile, validation, CanAdmin RBAC,
       GET rejection). *)
let test_patchbay_configured_keepers_and_set_keeper_group () =
  with_workspace @@ fun ~base_path ~config ->
  Alcotest.(check bool)
    "field_permissions declares Mutation.setKeeperGroup with CanAdmin" true
    (List.exists
       (fun (p, f, pr) ->
         p = "Mutation" && f = "setKeeperGroup"
         && pr = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p groups_dir;
  mkdir_p keepers_dir;
  write_raw (Filename.concat groups_dir "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  let keeper_path = Filename.concat keepers_dir "dev-one.toml" in
  write_raw keeper_path
    "[keeper]\nname = \"dev-one\"\ninstructions = \"Build cleanly\"\n";
  let read_q =
    "{ patchbay { configuredKeeperNames groups { id members { name } } } }"
  in
  let snap1 =
    exec_ok ~config ~allow_mutations:false read_q
    |> gql_member "data" |> gql_member "patchbay"
  in
  Alcotest.(check (list string))
    "configuredKeeperNames exposed on PatchbaySnapshot" [ "dev-one" ]
    (List.map gql_string (gql_list (gql_member "configuredKeeperNames" snap1)));
  (* Mutation.setKeeperGroup *)
  let set_mut =
    {|mutation SetKeeperGroup($keeperName: String!, $groupId: String) {
        setKeeperGroup(keeperName: $keeperName, groupId: $groupId) {
          __typename
          ... on SetKeeperGroupSuccess { keeperName groupId }
          ... on KeeperGroupNotFound { id }
          ... on KeeperProfileNotFound { keeperName }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let run_set ~caller ~keeper_name ~group_id =
    let gid_json =
      match group_id with None -> `Null | Some s -> `String s
    in
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc [ ("keeperName", `String keeper_name); ("groupId", gid_json) ])
      set_mut
  in
  let denied =
    run_set ~caller:worker ~keeper_name:"dev-one" ~group_id:(Some "builders")
  in
  Alcotest.(check bool)
    "worker denied setKeeperGroup" true
    (List.length (gql_list (gql_member "errors" denied)) >= 1);
  let get_rej =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false
      ~query:
        {|mutation { setKeeperGroup(keeperName: "dev-one", groupId: "builders") { __typename } }|}
      ()
  in
  Alcotest.(check bool)
    "GET rejects setKeeperGroup" true (get_rej.status = `Bad_request);
  let bad_traversal =
    run_set ~caller:admin ~keeper_name:"../escape" ~group_id:(Some "builders")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "traversal keeperName rejected" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" bad_traversal));
  let blank_gid =
    run_set ~caller:admin ~keeper_name:"dev-one" ~group_id:(Some "   ")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "blank groupId rejected" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" blank_gid));
  let missing_profile =
    run_set ~caller:admin ~keeper_name:"ghost-keeper" ~group_id:(Some "builders")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "missing keeper profile" "KeeperProfileNotFound"
    (gql_string (gql_member "__typename" missing_profile));
  let missing_group =
    run_set ~caller:admin ~keeper_name:"dev-one" ~group_id:(Some "no-such-group")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "missing target group" "KeeperGroupNotFound"
    (gql_string (gql_member "__typename" missing_group));
  let assigned =
    run_set ~caller:admin ~keeper_name:"dev-one" ~group_id:(Some "builders")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "admin assigns keeper group" "SetKeeperGroupSuccess"
    (gql_string (gql_member "__typename" assigned));
  Alcotest.(check (option string))
    "assigned groupId" (Some "builders")
    (gql_string_opt (gql_member "groupId" assigned));
  let snap2 =
    exec_ok ~config ~allow_mutations:false read_q
    |> gql_member "data" |> gql_member "patchbay"
  in
  let members2 =
    gql_list (gql_member "groups" snap2)
    |> List.hd |> gql_member "members" |> gql_list
    |> List.map (fun m -> gql_string (gql_member "name" m))
  in
  Alcotest.(check (list string))
    "snapshot cache invalidated immediately on assign" [ "dev-one" ] members2;
  let unassigned =
    run_set ~caller:admin ~keeper_name:"dev-one" ~group_id:None
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "admin unassigns keeper group" "SetKeeperGroupSuccess"
    (gql_string (gql_member "__typename" unassigned));
  Alcotest.(check (option string))
    "unassigned groupId is null" None
    (gql_string_opt (gql_member "groupId" unassigned));
  let snap3 =
    exec_ok ~config ~allow_mutations:false read_q
    |> gql_member "data" |> gql_member "patchbay"
  in
  let members3 =
    gql_list (gql_member "groups" snap3)
    |> List.hd |> gql_member "members" |> gql_list
  in
  Alcotest.(check int)
    "snapshot reflects unassign immediately" 0 (List.length members3)

(* 18a. The operator's editors do not open the definition of a person's
        Keeper: an Admin neither reads it through configSchema nor seats its
        Keeper in a group, which would add the group's instructions. *)
let test_a_persons_definition_is_not_opened () =
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_rbac_fixture.with_fixture ~base_path @@ fun fx ->
  let person = "kp-graphql-person" in
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"graphql-person" ~engine_name:person;
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  let path = Filename.concat keepers_dir (person ^ ".toml") in
  let written = "[keeper]\ninstructions = \"Only my owner reads this.\"\n" in
  write_raw path written;
  let caller = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let read =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("target", `String ("keeper:" ^ person)) ])
      "query($target: String!) { configSchema(target: $target) { __typename } }"
  in
  Alcotest.(check int)
    "configSchema refuses" 1
    (List.length (gql_list (gql_member "errors" read)));
  let seated =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("keeperName", `String person) ])
      {|mutation($keeperName: String!) {
          setKeeperGroup(keeperName: $keeperName, groupId: null) { __typename } }|}
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "setKeeperGroup refuses" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" seated));
  Alcotest.(check string)
    "the definition is as it was" written
    (In_channel.with_open_bin path In_channel.input_all)

(* 18b. setKeeperGroup, deleteKeeperGroup and the dashboard config patch
        wait for the locks the other group and Keeper writers hold. The
        test holds a lock, starts the write, and checks after
        [group_lock_wait_sec] that the write has not acted yet. Without the
        lock the write finishes well inside that window. *)
let group_lock_wait_sec = 0.3

let test_patchbay_group_membership_waits_for_locks () =
  with_workspace @@ fun ~base_path ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p groups_dir;
  mkdir_p keepers_dir;
  let group_path = Filename.concat groups_dir "builders.toml" in
  let write_group () =
    write_raw group_path
      "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n"
  in
  let keeper_path = Filename.concat keepers_dir "dev-one.toml" in
  let keeper_text ?group instructions =
    let group_line =
      match group with None -> "" | Some id -> Printf.sprintf "group = %S\n" id
    in
    Printf.sprintf "[keeper]\nname = \"dev-one\"\n%sinstructions = %S\n"
      group_line instructions
  in
  let write_keeper ?group instructions =
    write_raw keeper_path (keeper_text ?group instructions)
  in
  let declared_group () =
    let snap = Masc.Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
    match Masc.Keeper_types_profile.snapshot_keeper_declaration snap "dev-one" with
    | Ok decl -> decl.Masc.Keeper_types_profile.declared_group
    | Error _ -> Alcotest.fail "dev-one declaration is unreadable"
  in
  let declared_instructions () =
    let snap = Masc.Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
    match Masc.Keeper_types_profile.snapshot_profile_defaults snap "dev-one" with
    | Ok defaults -> defaults.Masc.Keeper_types_profile.instructions
    | Error error ->
        Alcotest.fail (Masc.Keeper_types_profile.keeper_toml_load_error_to_string error)
  in
  let typename field response =
    response |> gql_member "data" |> gql_member field
    |> gql_member "__typename" |> gql_string
  in
  let delete_group () =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      {|mutation($id: String!) { deleteKeeperGroup(id: $id) { __typename } }|}
    |> typename "deleteKeeperGroup"
  in
  let assign_group () =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("keeperName", `String "dev-one"); ("groupId", `String "builders") ])
      {|mutation($keeperName: String!, $groupId: String) {
          setKeeperGroup(keeperName: $keeperName, groupId: $groupId) {
            __typename
          }
        }|}
    |> typename "setKeeperGroup"
  in
  let group_lock = Config_dir_resolver.config_patch_lock_path ~base_path in
  mkdir_p (Filename.dirname group_lock);
  let holding lock_path body =
    match File_lock_eio.with_durable_lock_observed ~lock_path body with
    | File_lock_eio.Lock_not_acquired error ->
        Alcotest.failf "lock %s: %s" lock_path
          (File_lock_eio.durable_lock_error_to_string error)
    | File_lock_eio.Body_completed { value; _ } -> value
  in
  let holding_group_lock body = holding group_lock body in
  (* Only the Keeper manifest lock, not the runtime config lock taken after
     it, so the phase pins the manifest lock. *)
  let holding_keeper_lock body =
    holding (File_lock_eio.lock_file_path keeper_path) body
  in
  (* Start [mutation] while [hold] holds its lock, wait, run [meanwhile] still
     holding it, then let the mutation finish. *)
  let while_held hold mutation ~meanwhile =
    Eio.Switch.run @@ fun sw ->
    hold (fun () ->
        let pending = Eio.Fiber.fork_promise ~sw mutation in
        Eio_unix.sleep group_lock_wait_sec;
        meanwhile ();
        pending)
    |> Eio.Promise.await_exn
  in
  (* A delete waits for the group lock and sees the Keeper that joined. *)
  write_group ();
  write_keeper "Build cleanly";
  let deleted =
    while_held holding_group_lock delete_group ~meanwhile:(fun () ->
        Alcotest.(check bool) "delete waits for the group lock" true
          (Sys.file_exists group_path);
        write_keeper ~group:"builders" "Build cleanly")
  in
  Alcotest.(check string) "delete sees the Keeper that joined meanwhile"
    "GroupHasMembers" deleted;
  Alcotest.(check bool) "the group stays" true (Sys.file_exists group_path);
  (* An assignment waits for the group lock and sees the group deleted. *)
  write_keeper "Build cleanly";
  let assigned_to_deleted =
    while_held holding_group_lock assign_group ~meanwhile:(fun () ->
        Alcotest.(check (option string)) "assignment waits for the group lock"
          None (declared_group ());
        Unix.unlink group_path)
  in
  Alcotest.(check string) "assignment sees the group deleted meanwhile"
    "KeeperGroupNotFound" assigned_to_deleted;
  Alcotest.(check (option string)) "the Keeper joins no deleted group" None
    (declared_group ());
  (* An assignment waits for the Keeper manifest lock and edits the Keeper
     file as written meanwhile. *)
  write_group ();
  let assigned =
    while_held holding_keeper_lock assign_group ~meanwhile:(fun () ->
        Alcotest.(check (option string))
          "assignment waits for the Keeper manifest lock" None
          (declared_group ());
        write_keeper "Changed meanwhile")
  in
  Alcotest.(check string) "assignment lands after the other write"
    "SetKeeperGroupSuccess" assigned;
  Alcotest.(check (option string)) "the Keeper joins the group"
    (Some "builders") (declared_group ());
  Alcotest.(check (option string)) "the write made meanwhile is kept"
    (Some "Changed meanwhile") (declared_instructions ());
  (* A dashboard config patch of the Keeper file waits for the Keeper
     manifest lock too, and reads the file as written meanwhile. It names
     the hash of that file, so it lands only when it read the file after the
     other write. *)
  write_keeper "Build cleanly";
  let patch_group () =
    Server_dashboard_http_candle_config.config_patch_json ~config
      ~actor:"group-lock-test" ~caller:None
      ~body_str:
        (Yojson.Safe.to_string
           (`Assoc
             [ ( "target",
                 `Assoc
                   [ ("kind", `String "keeper"); ("keeper", `String "dev-one") ] );
               ("dry_run", `Bool false);
               ( "expected_sha256",
                 `String
                   (Server_dashboard_http_v2_envelope.sha256_hex
                      (keeper_text "Changed meanwhile")) );
               ( "changes",
                 `List
                   [ `Assoc
                       [ ("op", `String "set_scalar");
                         ("table", `String "keeper");
                         ("key", `String "group");
                         ("value", `String "builders") ] ] ) ]))
      ()
  in
  let patched =
    while_held holding_keeper_lock patch_group ~meanwhile:(fun () ->
        Alcotest.(check (option string))
          "the config patch waits for the Keeper manifest lock" None
          (declared_group ());
        write_keeper "Changed meanwhile")
  in
  (match patched with
   | Ok _ -> ()
   | Error (_, body) ->
       Alcotest.failf "the config patch was refused: %s"
         (Yojson.Safe.to_string body));
  Alcotest.(check (option string)) "the patch joins the group"
    (Some "builders") (declared_group ());
  Alcotest.(check (option string)) "the patch keeps the write made meanwhile"
    (Some "Changed meanwhile") (declared_instructions ())

(* 18c. deleteKeeperGroup refuses while a Keeper config journal awaits
        recovery. Recovery writes the journal's before-image back on
        restart, and that file names the group although no Keeper file does
        now. Once the journal is cleared, the same delete goes through. *)
let test_delete_keeper_group_waits_for_config_recovery () =
  with_workspace @@ fun ~base_path ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p groups_dir;
  mkdir_p keepers_dir;
  let group_path = Filename.concat groups_dir "builders.toml" in
  write_raw group_path
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  let keeper_path = Filename.concat keepers_dir "dev-one.toml" in
  write_raw keeper_path "[keeper]\nname = \"dev-one\"\ninstructions = \"after\"\n";
  let record =
    { Keeper_config_journal.tx_id = "tx-group-delete-fixture"
    ; keeper_name = "dev-one"
    ; manifest_before =
        Keeper_config_journal.Manifest_bytes
          "[keeper]\nname = \"dev-one\"\ngroup = \"builders\"\ninstructions = \"before\"\n"
    ; runtime_before = None
    ; manifest_path = keeper_path
    ; runtime_path = None
    ; started_at_unix = 0.0
    ; phase = Keeper_config_journal.Manifest_committed
    }
  in
  (match Keeper_config_journal.stage ~base_path record with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let delete_group () =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      {|mutation($id: String!) {
          deleteKeeperGroup(id: $id) {
            __typename
            ... on KeeperGroupValidationFailure { reason }
          }
        }|}
    |> gql_member "data" |> gql_member "deleteKeeperGroup"
  in
  let refused = delete_group () in
  Alcotest.(check string) "a pending journal refuses the delete"
    "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" refused));
  Alcotest.(check bool) "the refusal names the pending journal" true
    (Astring.String.is_infix ~affix:"awaits recovery (tx=tx-group-delete-fixture"
       (gql_string (gql_member "reason" refused)));
  Alcotest.(check bool) "the group file stays" true (Sys.file_exists group_path);
  (match
     Keeper_config_journal.clear
       ~journal_path:(Keeper_config_journal.journal_path_for_base_path ~base_path)
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check string) "the delete goes through once the journal is cleared"
    "DeleteKeeperGroupSuccess"
    (gql_string (gql_member "__typename" (delete_group ())));
  Alcotest.(check bool) "the group file is gone" false
    (Sys.file_exists group_path)

let test_patchbay_archetype_and_cover_roundtrip () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let save_mutation =
    {|mutation($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on SavePatchSuccess {
            patch { id archetype cover authority { __typename } toml }
          }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let run_save id toml =
    exec_ok ~config ~caller:worker ~allow_mutations:true
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      save_mutation
    |> gql_member "data" |> gql_member "savePatch"
  in
  (* Non-admin keeper can set optional archetype + slug cover without operator_authority. *)
  let slug_toml =
    "[patch]\nname = \"IT Studio\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\narchetype = \"pipeline\"\ncover = \"it-studio\"\n"
  in
  let r1 = run_save "it-studio" slug_toml in
  Alcotest.(check string)
    "slug cover saves without operator authority" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r1));
  let p1 = gql_member "patch" r1 in
  Alcotest.(check (option string))
    "archetype projects to PIPELINE" (Some "PIPELINE")
    (gql_string_opt (gql_member "archetype" p1));
  Alcotest.(check (option string))
    "cover projects to slug" (Some "it-studio")
    (gql_string_opt (gql_member "cover" p1));
  (* Safe same-origin root-relative asset path round-trips as well. *)
  let path_toml =
    "[patch]\nname = \"Goal Campaign\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\narchetype = \"goal\"\n\
     cover = \"/assets/lanes/custom.webp\"\n"
  in
  let r2 = run_save "goal-campaign" path_toml in
  Alcotest.(check string)
    "root-relative cover saves" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r2));
  (* Absent archetype/cover yield null. *)
  let plain_toml =
    "[patch]\nname = \"Plain\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n"
  in
  let r3 = run_save "plain-lane" plain_toml in
  Alcotest.(check string)
    "omitted archetype/cover saves" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r3));
  let snap =
    exec_ok ~config ~allow_mutations:false
      {|{ patchbay { patches { id archetype cover } } }|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  let find_patch id =
    List.find (fun p -> String.equal (gql_string (gql_member "id" p)) id) snap
  in
  let q1 = find_patch "it-studio" in
  Alcotest.(check (option string))
    "Query.patchbay archetype PIPELINE" (Some "PIPELINE")
    (gql_string_opt (gql_member "archetype" q1));
  Alcotest.(check (option string))
    "Query.patchbay cover it-studio" (Some "it-studio")
    (gql_string_opt (gql_member "cover" q1));
  let q2 = find_patch "goal-campaign" in
  Alcotest.(check (option string))
    "Query.patchbay archetype GOAL" (Some "GOAL")
    (gql_string_opt (gql_member "archetype" q2));
  Alcotest.(check (option string))
    "Query.patchbay cover path" (Some "/assets/lanes/custom.webp")
    (gql_string_opt (gql_member "cover" q2));
  let q3 = find_patch "plain-lane" in
  Alcotest.(check (option string))
    "Query.patchbay omitted archetype is null" None
    (gql_string_opt (gql_member "archetype" q3));
  Alcotest.(check (option string))
    "Query.patchbay omitted cover is null" None
    (gql_string_opt (gql_member "cover" q3));
  (* Reject unsafe covers (external scheme, protocol-relative, traversal) and unknown archetype. *)
  List.iter
    (fun (label, bad_toml) ->
      let res = run_save "bad-meta" bad_toml in
      Alcotest.(check string)
        (label ^ " rejected as PatchValidationFailure")
        "PatchValidationFailure"
        (gql_string (gql_member "__typename" res)))
    [ ( "https cover"
      , "[patch]\nname = \"Bad\"\ndescription = \"\"\nenabled = true\n\
         operator_authority = false\ncover = \"https://evil.example/x.png\"\n" )
    ; ( "protocol-relative cover"
      , "[patch]\nname = \"Bad\"\ndescription = \"\"\nenabled = true\n\
         operator_authority = false\ncover = \"//evil.example/x.png\"\n" )
    ; ( "traversal cover"
      , "[patch]\nname = \"Bad\"\ndescription = \"\"\nenabled = true\n\
         operator_authority = false\ncover = \"../bad\"\n" )
    ; ( "unknown archetype"
      , "[patch]\nname = \"Bad\"\ndescription = \"\"\nenabled = true\n\
         operator_authority = false\narchetype = \"invalid\"\n" )
    ];
  (* deletePatch on a fresh workspace without config_root returns PatchNotFound
     without creating stray config directories. *)
  let fresh_base = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir fresh_base)
    (fun () ->
      let fresh_cfg = Workspace_utils.default_config fresh_base in
      let fresh_root =
        Config_dir_resolver.config_root_path_for_base_path ~base_path:fresh_base
      in
      let del_res =
        exec_ok ~config:fresh_cfg ~caller:worker ~allow_mutations:true
          {|mutation { deletePatch(id: "absent") { __typename ... on PatchNotFound { id } } }|}
        |> gql_member "data" |> gql_member "deletePatch"
      in
      Alcotest.(check string)
        "deletePatch without config_root returns PatchNotFound" "PatchNotFound"
        (gql_string (gql_member "__typename" del_res));
      Alcotest.(check bool)
        "deletePatch does not create stray config_root" false
        (Sys.file_exists fresh_root))

let test_patchbay_mounted_bays_and_layout () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let patch_fields =
    {|id toml mounted
      bays { bayId title modules }
      layout {
        bays { index bayId title pinned modules { address kind slotIndex } }
        cables { cableId geometry fromBay fromSlot toBay toSlot }
      }|}
  in
  let save_mutation =
    Printf.sprintf
      {|mutation($id: String!, $toml: String!) {
          savePatch(id: $id, toml: $toml) {
            __typename
            ... on SavePatchSuccess { patch { %s } }
            ... on PatchValidationFailure { reason }
            ... on PatchAuthorityDenied { reason }
          }
        }|}
      patch_fields
  in
  let run_save id toml =
    exec_ok ~config ~caller:worker ~allow_mutations:true
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      save_mutation
    |> gql_member "data" |> gql_member "savePatch"
  in
  let cable id from_jack to_jack =
    Printf.sprintf
      "\n[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"now\"\n\
       when = \"any\"\nexclude_actor = false\n"
      id from_jack to_jack
  in
  let has_substr ~needle text =
    let nlen = String.length needle in
    let tlen = String.length text in
    let rec loop i =
      if i > tlen - nlen then false
      else if String.equal (String.sub text i nlen) needle then true
      else loop (i + 1)
    in
    nlen = 0 || (tlen >= nlen && loop 0)
  in
  (* One pinned stage, a card with no cable, a two-way fan-out that joins
     again, and a cable back from the join to one branch. *)
  let diamond_toml =
    "[patch]\nname = \"Diamond\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\nmounted = [\"tool:masc_transition\"]\n\n\
     [[bays]]\nid = \"intake\"\ntitle = \"입구\"\nmodules = [\"domain:tasks\"]\n"
    ^ cable "f1" "domain:tasks.out.task_submitted" "keeper:a.in.inbox"
    ^ cable "f2" "domain:tasks.out.task_submitted" "keeper:b.in.inbox"
    ^ cable "j1" "keeper:a.out.task_submitted" "keeper:na.in.inbox"
    ^ cable "j2" "keeper:b.out.task_submitted" "keeper:na.in.inbox"
    ^ cable "fb" "keeper:na.out.turn_closed" "keeper:a.in.inbox"
  in
  let saved = run_save "diamond" diamond_toml in
  Alcotest.(check string)
    "patch with mounted and bays saves" "SavePatchSuccess"
    (gql_string (gql_member "__typename" saved));
  let check_patch label patch =
    Alcotest.(check (list string))
      (label ^ ": mounted") [ "tool:masc_transition" ]
      (List.map gql_string (gql_list (gql_member "mounted" patch)));
    Alcotest.(check (list (triple string string (list string))))
      (label ^ ": pinned bays")
      [ ("intake", "입구", [ "domain:tasks" ]) ]
      (List.map
         (fun bay ->
           ( gql_string (gql_member "bayId" bay),
             gql_string (gql_member "title" bay),
             List.map gql_string (gql_list (gql_member "modules" bay)) ))
         (gql_list (gql_member "bays" patch)));
    let toml = gql_string (gql_member "toml" patch) in
    Alcotest.(check bool)
      (label ^ ": toml keeps mounted") true
      (has_substr ~needle:"mounted = [\"tool:masc_transition\"]" toml);
    Alcotest.(check bool)
      (label ^ ": toml keeps the bay") true
      (has_substr ~needle:"[[bays]]\nid = \"intake\"" toml);
    let layout = gql_member "layout" patch in
    let stage bay =
      ( gql_int (gql_member "index" bay),
        gql_string (gql_member "bayId" bay),
        gql_bool (gql_member "pinned" bay) )
    in
    let cards bay =
      List.map
        (fun card ->
          ( gql_string (gql_member "address" card),
            gql_string (gql_member "kind" card),
            gql_int (gql_member "slotIndex" card) ))
        (gql_list (gql_member "modules" bay))
    in
    let bays = gql_list (gql_member "bays" layout) in
    Alcotest.(check (list (triple int string bool)))
      (label ^ ": stages left to right")
      [
        (0, "intake", true);
        (1, "stage-1", false);
        (2, "stage-2", false);
        (3, "stage-3", false);
      ]
      (List.map stage bays);
    Alcotest.(check (list (list (triple string string int))))
      (label ^ ": one card per module, top to bottom")
      [
        [ ("domain:tasks", "TASKS", 0) ];
        [ ("tool:masc_transition", "TOOL", 0) ];
        [ ("keeper:a", "KEEPER", 0); ("keeper:b", "KEEPER", 1) ];
        [ ("keeper:na", "KEEPER", 0) ];
      ]
      (List.map cards bays);
    Alcotest.(check (list (pair string (pair string (list int)))))
      (label ^ ": cable runs")
      [
        ("f1", ("FORWARD", [ 0; 0; 2; 0 ]));
        ("f2", ("FORWARD", [ 0; 0; 2; 1 ]));
        ("j1", ("FORWARD", [ 2; 0; 3; 0 ]));
        ("j2", ("FORWARD", [ 2; 1; 3; 0 ]));
        ("fb", ("FEEDBACK", [ 3; 0; 2; 0 ]));
      ]
      (List.map
         (fun routed ->
           ( gql_string (gql_member "cableId" routed),
             ( gql_string (gql_member "geometry" routed),
               List.map
                 (fun key -> gql_int (gql_member key routed))
                 [ "fromBay"; "fromSlot"; "toBay"; "toSlot" ] ) ))
         (gql_list (gql_member "cables" layout)))
  in
  check_patch "savePatch" (gql_member "patch" saved);
  let listed =
    exec_ok ~config ~allow_mutations:false
      (Printf.sprintf "{ patchbay { patches { %s } } }" patch_fields)
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  (match listed with
  | [ patch ] -> check_patch "Query.patchbay" patch
  | other ->
      Alcotest.failf "expected one patch from Query.patchbay, got %d"
        (List.length other));
  (* A patch with neither key lays out from its cables alone. *)
  let plain =
    run_save "plain"
      ("[patch]\nname = \"Plain\"\ndescription = \"\"\nenabled = true\n\
        operator_authority = false\n"
      ^ cable "c1" "domain:tasks.out.task_submitted" "keeper:a.in.inbox")
  in
  let plain_patch = gql_member "patch" plain in
  Alcotest.(check int)
    "no mounted" 0
    (List.length (gql_list (gql_member "mounted" plain_patch)));
  Alcotest.(check int)
    "no pinned bays" 0
    (List.length (gql_list (gql_member "bays" plain_patch)));
  Alcotest.(check (list (pair string bool)))
    "two automatic stages"
    [ ("stage-1", false); ("stage-2", false) ]
    (List.map
       (fun bay ->
         (gql_string (gql_member "bayId" bay), gql_bool (gql_member "pinned" bay)))
       (gql_list (gql_member "bays" (gql_member "layout" plain_patch))));
  (* A bay that pins a module twice is refused before anything is written. *)
  let refused =
    run_save "twice"
      "[patch]\nname = \"Twice\"\n\n[[bays]]\nid = \"b1\"\nmodules = [\"keeper:a\"]\n\n\
       [[bays]]\nid = \"b2\"\nmodules = [\"keeper:a\"]\n"
  in
  Alcotest.(check string)
    "a module pinned in two bays is refused" "PatchValidationFailure"
    (gql_string (gql_member "__typename" refused))

(* Query.patchbayDock: one drop on the editor's unsaved document. *)
let test_patchbay_dock () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let query =
    {|query($patchId: String!, $toml: String!,
            $subject: PatchbayDockSubjectInput!,
            $target: PatchbayDockTargetInput!,
            $answers: [PatchbayDockAnswerInput!]!) {
        patchbayDock(patchId: $patchId, toml: $toml, subject: $subject,
                     target: $target, answers: $answers) {
          __typename
          ... on PatchbayDocked {
            focusModule
            patch {
              id mounted
              cables { fromJack toJack }
              layout { bays { modules { address } } }
            }
          }
          ... on PatchbayDockNeedsAnswers {
            questions {
              __typename
              ... on PatchbayDockTextQuestion { fieldId required suggestions slug }
              ... on PatchbayDockSelectQuestion { fieldId defaultKey options { key } }
              ... on PatchbayDockNumberQuestion { fieldId minNumber defaultNumber }
              ... on PatchbayDockListQuestion { fieldId minItems defaultItems }
              ... on PatchbayDockFlagQuestion { fieldId defaultFlag }
              ... on PatchbayDockAuthorityQuestion { fieldId detail }
            }
            rejected { fieldId refusal detail }
          }
          ... on PatchbayDockRefused { code detail }
          ... on PatchValidationFailure { reason }
        }
      }|}
  in
  let draft =
    "[patch]\nname = \"Draft\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n"
  in
  let run ?(caller = worker) ?(toml = draft) ?(answers = []) subject target =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc
           [ ("patchId", `String "draft")
           ; ("toml", `String toml)
           ; ("subject", `Assoc subject)
           ; ("target", `Assoc target)
           ; ("answers", `List answers)
           ])
      query
  in
  let dock ?caller ?toml ?answers subject target =
    run ?caller ?toml ?answers subject target
    |> gql_member "data" |> gql_member "patchbayDock"
  in
  let typename reply = gql_string (gql_member "__typename" reply) in
  let error_count response = List.length (gql_list (gql_member "errors" response)) in
  (* A cable from a jack to a jack needs no answer. *)
  let wired =
    dock
      [ ("cableFromJack", `String "keeper:scout.out.turn_closed") ]
      [ ("inJack", `String "keeper:reader.in.inbox") ]
  in
  Alcotest.(check string) "a cable docks at once" "PatchbayDocked" (typename wired);
  Alcotest.(check (list (pair string string)))
    "the docked document has the cable"
    [ ("keeper:scout.out.turn_closed", "keeper:reader.in.inbox") ]
    (List.map
       (fun cable ->
         ( gql_string (gql_member "fromJack" cable)
         , gql_string (gql_member "toJack" cable) ))
       (gql_list (gql_member "cables" (gql_member "patch" wired))));
  let stored =
    exec_ok ~config ~caller:worker "{ patchbay { patches { id } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  Alcotest.(check int) "nothing is stored" 0 (List.length stored);
  (* A new keeper is asked for by name, then mounted on its own stage. *)
  let template = [ ("template", `String "KEEPER") ] in
  let gap = [ ("bayGap", `Int 0) ] in
  let asked = dock template gap in
  Alcotest.(check string)
    "a template waits for its name" "PatchbayDockNeedsAnswers" (typename asked);
  Alcotest.(check (list (pair string string)))
    "with one text question"
    [ ("PatchbayDockTextQuestion", "keeper_name") ]
    (List.map
       (fun question ->
         (typename question, gql_string (gql_member "fieldId" question)))
       (gql_list (gql_member "questions" asked)));
  Alcotest.(check bool)
    "and nothing rejected yet" true
    (gql_member "rejected" asked = `Null);
  let named =
    dock template gap
      ~answers:
        [ `Assoc [ ("fieldId", `String "keeper_name"); ("text", `String "writer") ] ]
  in
  Alcotest.(check string) "the answer docks it" "PatchbayDocked" (typename named);
  Alcotest.(check (option string))
    "the new card is the one to show" (Some "keeper:writer")
    (gql_string_opt (gql_member "focusModule" named));
  Alcotest.(check (list string))
    "it is mounted" [ "keeper:writer" ]
    (List.map gql_string
       (gql_list (gql_member "mounted" (gql_member "patch" named))));
  Alcotest.(check (list (list string)))
    "and laid out on a stage of its own"
    [ [ "keeper:writer" ] ]
    (List.map
       (fun bay ->
         List.map
           (fun placed -> gql_string (gql_member "address" placed))
           (gql_list (gql_member "modules" bay)))
       (gql_list
          (gql_member "bays" (gql_member "layout" (gql_member "patch" named)))));
  (* An answer of the wrong kind keeps the question open and says which. *)
  let wrong =
    dock template gap
      ~answers:[ `Assoc [ ("fieldId", `String "keeper_name"); ("flag", `Bool true) ] ]
  in
  Alcotest.(check string)
    "a wrong answer still waits" "PatchbayDockNeedsAnswers" (typename wrong);
  Alcotest.(check (option string))
    "on the question it was for" (Some "keeper_name")
    (gql_string_opt (gql_member "fieldId" (gql_member "rejected" wrong)));
  (* A tool card only sends. *)
  let refused =
    dock
      [ ("cableFromJack", `String "keeper:scout.out.turn_closed") ]
      [ ("inCard", `String "tool:masc_transition") ]
  in
  Alcotest.(check (pair string string))
    "a cable into a tool card is refused"
    ("PatchbayDockRefused", "OUTPUT_ONLY_TARGET")
    (typename refused, gql_string (gql_member "code" refused));
  (* A drag asks once which of its targets take it. *)
  let checks =
    exec_ok ~config ~caller:worker
      ~variables_json:
        (`Assoc
           [ ("patchId", `String "draft")
           ; ("toml", `String draft)
           ; ( "subject"
             , `Assoc
                 [ ("cableFromJack", `String "keeper:scout.out.turn_closed") ] )
           ; ( "targets"
             , `List
                 [ `Assoc [ ("inJack", `String "keeper:reader.in.inbox") ]
                 ; `Assoc [ ("inCard", `String "tool:masc_transition") ]
                 ] )
           ])
      {|query($patchId: String!, $toml: String!,
              $subject: PatchbayDockSubjectInput!,
              $targets: [PatchbayDockTargetInput!]!) {
          patchbayDockTargets(patchId: $patchId, toml: $toml, subject: $subject,
                              targets: $targets) {
            __typename
            ... on PatchbayDockTargets { checks { refusal detail } }
            ... on PatchValidationFailure { reason }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbayDockTargets"
  in
  Alcotest.(check string)
    "targets are checked" "PatchbayDockTargets" (typename checks);
  Alcotest.(check (list (option string)))
    "in the order sent: the jack takes the cable, the tool card does not"
    [ None; Some "OUTPUT_ONLY_TARGET" ]
    (List.map
       (fun check -> gql_string_opt (gql_member "refusal" check))
       (gql_list (gql_member "checks" checks)));
  (* A document that is not a patch is said to be one, not dropped on. *)
  let broken =
    dock ~toml:"[patch"
      [ ("module", `String "keeper:scout") ]
      gap
  in
  Alcotest.(check string)
    "a draft that does not parse" "PatchValidationFailure" (typename broken);
  (* Exactly one field of a one-of input. *)
  Alcotest.(check bool)
    "a subject with two fields set is an error" true
    (error_count
       (run
          [ ("module", `String "keeper:scout"); ("template", `String "KEEPER") ]
          gap)
     >= 1);
  Alcotest.(check bool)
    "a target with no field set is an error" true
    (error_count (run [ ("module", `String "keeper:scout") ] []) >= 1);
  (* Docking is for callers who may save a patch. *)
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-read-only-dock")
  in
  let read_only =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "read-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanReadState ];
           })
      ()
  in
  Alcotest.(check bool)
    "a read-only caller is denied" true
    (error_count (run ~caller:read_only [ ("module", `String "keeper:scout") ] gap)
     >= 1);
  Alcotest.(check bool)
    "field_permissions declares both dock queries" true
    (List.for_all
       (fun dock_field ->
         List.exists
           (fun (parent, field, perm) ->
             parent = "Query" && field = dock_field
             && perm = Graphql_api.Holds Masc_domain.CanBroadcast)
           Graphql_api.field_permissions)
       [ "patchbayDock"; "patchbayDockTargets" ])

let test_patchbay_draft () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let query =
    {|query($patchId: String!, $toml: String!) {
        patchbayDraft(patchId: $patchId, toml: $toml) {
          __typename
          ... on PatchbayDraftView {
            patch {
              id
              cables { fromJack toJack }
              layout {
                bays { index pinned modules { address slotIndex } }
                cables { cableId geometry fromBay toBay }
              }
            }
          }
          ... on PatchValidationFailure { reason }
        }
      }|}
  in
  let run ?(caller = worker) ?(patch_id = "draft") toml =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc [ ("patchId", `String patch_id); ("toml", `String toml) ])
      query
  in
  let view ?caller ?patch_id toml =
    run ?caller ?patch_id toml |> gql_member "data" |> gql_member "patchbayDraft"
  in
  let typename reply = gql_string (gql_member "__typename" reply) in
  let cable id from_jack to_jack =
    Printf.sprintf
      "\n[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"now\"\n\
       when = \"any\"\nexclude_actor = false\n"
      id from_jack to_jack
  in
  let header =
    "[patch]\nname = \"Draft\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n"
  in
  (* Two keepers side by side between a source and a keeper that hears both. *)
  let fan_out =
    header
    ^ cable "f1" "domain:tasks.out.task_submitted" "keeper:a.in.inbox"
    ^ cable "f2" "domain:tasks.out.task_submitted" "keeper:b.in.inbox"
    ^ cable "j1" "keeper:a.out.turn_closed" "keeper:na.in.inbox"
    ^ cable "j2" "keeper:b.out.turn_closed" "keeper:na.in.inbox"
  in
  let stages reply =
    List.map
      (fun bay ->
        ( gql_int (gql_member "index" bay),
          List.map
            (fun card ->
              ( gql_string (gql_member "address" card),
                gql_int (gql_member "slotIndex" card) ))
            (gql_list (gql_member "modules" bay)) ))
      (gql_list
         (gql_member "bays" (gql_member "layout" (gql_member "patch" reply))))
  in
  let drawn = view fan_out in
  Alcotest.(check string)
    "an unsaved document comes back as a patch" "PatchbayDraftView"
    (typename drawn);
  Alcotest.(check string) "under the id it was sent with" "draft"
    (gql_string (gql_member "id" (gql_member "patch" drawn)));
  Alcotest.(check (list (pair int (list (pair string int)))))
    "its cards stand on three stages, the two keepers one above the other"
    [
      (0, [ ("domain:tasks", 0) ]);
      (1, [ ("keeper:a", 0); ("keeper:b", 1) ]);
      (2, [ ("keeper:na", 0) ]);
    ]
    (stages drawn);
  Alcotest.(check (list (triple string int int)))
    "each cable is routed between the stages of its two cards"
    [ ("f1", 0, 1); ("f2", 0, 1); ("j1", 1, 2); ("j2", 1, 2) ]
    (List.sort compare
       (List.map
          (fun routed ->
            ( gql_string (gql_member "cableId" routed),
              gql_int (gql_member "fromBay" routed),
              gql_int (gql_member "toBay" routed) ))
          (gql_list
             (gql_member "cables"
                (gql_member "layout" (gql_member "patch" drawn))))));
  (* The view follows the document sent, not a stored one. *)
  let shorter =
    view (header ^ cable "f1" "domain:tasks.out.task_submitted" "keeper:a.in.inbox")
  in
  Alcotest.(check (list (pair int (list (pair string int)))))
    "a document with one cable has two stages"
    [ (0, [ ("domain:tasks", 0) ]); (1, [ ("keeper:a", 0) ]) ]
    (stages shorter);
  let stored =
    exec_ok ~config ~caller:worker "{ patchbay { patches { id } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  Alcotest.(check int) "nothing is stored" 0 (List.length stored);
  (* What is not a patch is said so, not drawn. *)
  Alcotest.(check string)
    "a document that does not parse" "PatchValidationFailure"
    (typename (view "[patch"));
  Alcotest.(check string)
    "an id no patch file may have" "PatchValidationFailure"
    (typename (view ~patch_id:"../escape" fan_out));
  (* Reading a draft needs no more than reading the patchbay does. *)
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-read-only-draft")
  in
  let read_only =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "read-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanReadState ];
           })
      ()
  in
  Alcotest.(check string)
    "a read-only caller reads a draft" "PatchbayDraftView"
    (typename (view ~caller:read_only fan_out));
  Alcotest.(check bool)
    "field_permissions declares the draft query as a read" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "patchbayDraft"
         && perm = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions)

let test_patchbay_reseat () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let query =
    {|query($patchId: String!, $toml: String!, $seat: String!, $occupant: String!) {
        patchbayReseat(patchId: $patchId, toml: $toml, seat: $seat, occupant: $occupant) {
          __typename
          ... on PatchbayDraftView {
            patch {
              id
              toml
              cables { fromJack toJack gate }
              layout { bays { modules { address } } }
            }
          }
          ... on PatchValidationFailure { reason }
        }
      }|}
  in
  (* The shape of a shipped template: role seats, and a gate that names one. *)
  let draft =
    "[patch]\nname = \"Seats\"\ndescription = \"\"\nenabled = false\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"approved\"\nfrom = \"group:workers.out.verdict_approved\"\n\
     to = \"keeper:coordinator.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\ngate = \"group_has_idle:workers\"\n"
  in
  let reseat ?(caller = worker) ?(toml = draft) seat occupant =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc
           [ ("patchId", `String "seats")
           ; ("toml", `String toml)
           ; ("seat", `String seat)
           ; ("occupant", `String occupant)
           ])
      query
    |> gql_member "data" |> gql_member "patchbayReseat"
  in
  let typename reply = gql_string (gql_member "__typename" reply) in
  let cables reply =
    List.map
      (fun cable ->
        ( gql_string (gql_member "fromJack" cable),
          gql_string (gql_member "toJack" cable),
          gql_string_opt (gql_member "gate" cable) ))
      (gql_list (gql_member "cables" (gql_member "patch" reply)))
  in
  let cards reply =
    List.concat_map
      (fun bay ->
        List.map
          (fun card -> gql_string (gql_member "address" card))
          (gql_list (gql_member "modules" bay)))
      (gql_list
         (gql_member "bays" (gql_member "layout" (gql_member "patch" reply))))
  in
  (* A Keeper takes the coordinator's seat: the cable end and the card follow. *)
  let with_alice = reseat "keeper:coordinator" "keeper:alice" in
  Alcotest.(check string)
    "the reseated document comes back as a patch" "PatchbayDraftView"
    (typename with_alice);
  Alcotest.(check (list (triple string string (option string))))
    "the cable ends at the occupant"
    [ ( "group:workers.out.verdict_approved",
        "keeper:alice.in.inbox",
        Some "group_has_idle:workers" ) ]
    (cables with_alice);
  Alcotest.(check (list string))
    "the card on the stage is the occupant's"
    [ "group:workers"; "keeper:alice" ]
    (List.sort String.compare (cards with_alice));
  (* A group takes the workers' seat: the gate that named the seat follows. *)
  let with_builders = reseat "group:workers" "group:builders" in
  Alcotest.(check (list (triple string string (option string))))
    "the cable start and the gate name the occupant"
    [ ( "group:builders.out.verdict_approved",
        "keeper:coordinator.in.inbox",
        Some "group_has_idle:builders" ) ]
    (cables with_builders);
  (* The answer is a document: sent back, the next seat is filled on top of it. *)
  let both =
    reseat
      ~toml:(gql_string (gql_member "toml" (gql_member "patch" with_builders)))
      "keeper:coordinator" "keeper:alice"
  in
  Alcotest.(check (list (triple string string (option string))))
    "two seats filled one after the other"
    [ ( "group:builders.out.verdict_approved",
        "keeper:alice.in.inbox",
        Some "group_has_idle:builders" ) ]
    (cables both);
  let stored =
    exec_ok ~config ~caller:worker "{ patchbay { patches { id } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  Alcotest.(check int) "nothing is stored" 0 (List.length stored);
  (* What cannot be done is said, with the reason. *)
  let reason reply =
    Alcotest.(check string)
      "refused as a validation failure" "PatchValidationFailure" (typename reply);
    gql_string (gql_member "reason" reply)
  in
  Alcotest.(check string)
    "a seat the patch does not name"
    "nothing in this patch names keeper:nobody"
    (reason (reseat "keeper:nobody" "keeper:alice"));
  Alcotest.(check bool)
    "a group in a Keeper's seat has no in.inbox" true
    (String.length (reason (reseat "keeper:coordinator" "group:builders")) > 0);
  Alcotest.(check bool)
    "an occupant that is not a module address" true
    (String.length (reason (reseat "keeper:coordinator" "alice")) > 0);
  Alcotest.(check bool)
    "a draft that does not parse" true
    (String.length (reason (reseat ~toml:"[patch" "keeper:coordinator" "keeper:alice")) > 0);
  (* Reading a reseated draft needs no more than reading the patchbay does. *)
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-read-only-reseat")
  in
  let read_only =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "read-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanReadState ];
           })
      ()
  in
  Alcotest.(check string)
    "a read-only caller reads a reseated draft" "PatchbayDraftView"
    (typename (reseat ~caller:read_only "keeper:coordinator" "keeper:alice"));
  Alcotest.(check bool)
    "field_permissions declares the reseat query as a read" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "patchbayReseat"
         && perm = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions)

let test_patchbay_ai_cover_generation () =
  with_workspace @@ fun ~base_path ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let gen_mutation =
    {|mutation($title: String!, $archetype: PatchbayLaneArchetype) {
        generateLaneCover(archetype: $archetype, title: $title) {
          __typename
          ... on GenerateLaneCoverSuccess { coverUrl runtimeId }
          ... on LaneCoverGeneratorUnavailable { reason }
          ... on LaneCoverValidationFailure { reason }
        }
      }|}
  in
  let avail_query = "{ patchbay { aiCoverAvailable } }" in
  let query_avail caller =
    exec_ok ~config ~caller ~allow_mutations:false avail_query
    |> gql_member "data" |> gql_member "patchbay"
    |> gql_member "aiCoverAvailable" |> gql_bool
  in
  let sample_url =
    "/api/v1/attachments/att_" ^ String.make 64 'a'
  in
  let captured_prompt = ref "" in
  (* 1. With available stub generator: worker still sees false and is denied mutation;
        admin sees true, validates the title, sanitizes prompt, and succeeds. *)
  Graphql_api.with_lane_cover_generator_for_test
    ~is_available:(fun () -> true)
    ~generate:(fun ~base_path:_ ~prompt ->
      captured_prompt := prompt;
      Ok (sample_url, "gemini-image"))
    (fun () ->
      Alcotest.(check bool)
        "worker sees aiCoverAvailable=false even when generator is ready" false
        (query_avail worker);
      let worker_denied =
        exec_ok ~config ~caller:worker ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String "IT Studio") ])
          gen_mutation
      in
      Alcotest.(check bool)
        "worker denied Mutation.generateLaneCover (CanAdmin)" true
        (List.length (gql_list (gql_member "errors" worker_denied)) >= 1);
      Alcotest.(check bool)
        "admin sees aiCoverAvailable=true" true (query_avail admin);
      let blank_res =
        exec_ok ~config ~caller:admin ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String "   ") ])
          gen_mutation
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "blank title -> LaneCoverValidationFailure" "LaneCoverValidationFailure"
        (gql_string (gql_member "__typename" blank_res));
      let long_title_res =
        exec_ok ~config ~caller:admin ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String (String.make 161 'x')) ])
          gen_mutation
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "overlong title -> LaneCoverValidationFailure"
        "LaneCoverValidationFailure"
        (gql_string (gql_member "__typename" long_title_res));
      let ok_res =
        exec_ok ~config ~caller:admin ~allow_mutations:true
          ~variables_json:
            (`Assoc
              [ ("title", `String "Release `Ops`\n\"Pipe's\"")
              ; ("archetype", `String "PIPELINE")
              ])
          gen_mutation
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "admin generateLaneCover succeeds" "GenerateLaneCoverSuccess"
        (gql_string (gql_member "__typename" ok_res));
      Alcotest.(check string)
        "coverUrl preserved" sample_url
        (gql_string (gql_member "coverUrl" ok_res));
      Alcotest.(check string)
        "runtimeId preserved" "gemini-image"
        (gql_string (gql_member "runtimeId" ok_res));
      Alcotest.(check bool)
        "the prompt has the motif of the lane's archetype" true
        (String_util.contains_substring !captured_prompt
           (String.trim
              (Prompt_registry.get_prompt
                 Prompt_names.patchbay_lane_cover_motif_pipeline)));
      Alcotest.(check bool)
        "and the title of the lane" true
        (String_util.contains_substring !captured_prompt "Release Ops");
      Alcotest.(check bool)
        "prompt strips newlines, backticks, and quotes" false
        (String.contains !captured_prompt '\n'
         || String.contains !captured_prompt '`'
         || String.contains !captured_prompt '"'
         || String.contains !captured_prompt '\''));
  (* 2. No configured image generator -> aiCoverAvailable=false and graceful unavailable. *)
  Graphql_api.with_lane_cover_generator_for_test
    ~is_available:(fun () -> false)
    ~generate:(fun ~base_path:_ ~prompt:_ ->
      Alcotest.fail "generate should not run when unavailable")
    (fun () ->
      Alcotest.(check bool)
        "admin sees aiCoverAvailable=false when unconfigured" false
        (query_avail admin);
      let unavail_res =
        exec_ok ~config ~caller:admin ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String "Release") ])
          gen_mutation
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "no generator -> LaneCoverGeneratorUnavailable"
        "LaneCoverGeneratorUnavailable"
        (gql_string (gql_member "__typename" unavail_res)));
  (* 3. Quota exhaustion error returns graceful LaneCoverGeneratorUnavailable (HTTP 200)
        and scrubs raw host base_path. *)
  Graphql_api.with_lane_cover_generator_for_test
    ~is_available:(fun () -> true)
    ~generate:(fun ~base_path:_ ~prompt:_ ->
      Error (Printf.sprintf "quota_exhausted at %s/cache" base_path))
    (fun () ->
      let resp =
        Graphql_api.handle_query ~config ~caller:admin ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String "Campaign") ])
          ~query:gen_mutation ()
      in
      Alcotest.(check bool) "HTTP 200 on quota_exhausted" true (resp.status = `OK);
      let quota_res =
        Yojson.Safe.from_string resp.body
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "quota error -> LaneCoverGeneratorUnavailable"
        "LaneCoverGeneratorUnavailable"
        (gql_string (gql_member "__typename" quota_res));
      let reason = gql_string (gql_member "reason" quota_res) in
      let contains_substr ~needle text =
        let nlen = String.length needle and tlen = String.length text in
        let rec loop i =
          if i > tlen - nlen then false
          else if String.equal (String.sub text i nlen) needle then true
          else loop (i + 1)
        in
        nlen > 0 && loop 0
      in
      Alcotest.(check bool)
        "quota reason scrubs raw host base_path" false
        (contains_substr ~needle:base_path reason))

let test_patchbay_out_jacks_produced () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let patches_dir = Filename.concat config_root "patches" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p groups_dir;
  mkdir_p patches_dir;
  mkdir_p keepers_dir;
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "alice.toml")
    "[keeper]\nname = \"alice\"\ngroup = \"reviewers\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat patches_dir "prod-check.toml")
    "[patch]\nname = \"Producer Check\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-live\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alice.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-dead\"\nfrom = \"tool:masc_transition.out.called\"\n\
     to = \"keeper:alice.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  (* RFC §7.9: PatchbayOutJack is not a Node and must not carry an id field. *)
  let type_json =
    exec_ok ~config ~allow_mutations:false
      {|{ __type(name: "PatchbayOutJack") { fields { name } } }|}
    |> gql_member "data" |> gql_member "__type"
  in
  let field_names =
    gql_list (gql_member "fields" type_json)
    |> List.map (fun f -> gql_string (gql_member "name" f))
  in
  Alcotest.(check (list string))
    "PatchbayOutJack fields omit id" [ "jack"; "produced"; "parts" ] field_names;
  let snap =
    exec_ok ~config ~allow_mutations:false
      {|{
          patchbay {
            outJacks { jack produced }
            groups { id outJacks { jack produced } }
            availableTools { toolName outJacks { jack produced } }
            patches { id cables { id fromJack fromJackProduced } }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbay"
  in
  let find_jack rows target =
    match
      List.find_opt
        (fun r -> String.equal (gql_string (gql_member "jack" r)) target)
        rows
    with
    | Some r -> gql_bool (gql_member "produced" r)
    | None -> Alcotest.failf "missing outJack %s" target
  in
  let out_jacks = gql_list (gql_member "outJacks" snap) in
  Alcotest.(check bool)
    "domain:tasks.out.task_submitted produced" true
    (find_jack out_jacks "domain:tasks.out.task_submitted");
  Alcotest.(check bool)
    "keeper:alice.out.turn_closed produced" true
    (find_jack out_jacks "keeper:alice.out.turn_closed");
  Alcotest.(check bool)
    "the removed Artifacts source is absent from the catalog" false
    (List.exists (fun row -> String.equal (gql_string (gql_member "jack" row))
       "domain:artifacts.out.artifact_published") out_jacks);
  let tool_row =
    gql_list (gql_member "availableTools" snap)
    |> List.find (fun r ->
           String.equal (gql_string (gql_member "toolName" r)) "masc_transition")
  in
  let tool_jacks = gql_list (gql_member "outJacks" tool_row) in
  Alcotest.(check bool)
    "tool:masc_transition.out.succeeded produced" true
    (find_jack tool_jacks "tool:masc_transition.out.succeeded");
  Alcotest.(check bool)
    "tool:masc_transition.out.called unproduced" false
    (find_jack tool_jacks "tool:masc_transition.out.called");
  let cables =
    gql_list (gql_member "patches" snap)
    |> List.hd |> gql_member "cables" |> gql_list
  in
  let cable_produced cid =
    cables
    |> List.find (fun c -> String.equal (gql_string (gql_member "id" c)) cid)
    |> gql_member "fromJackProduced" |> gql_bool
  in
  Alcotest.(check bool) "c-live fromJackProduced" true (cable_produced "c-live");
  Alcotest.(check bool) "c-dead fromJackProduced" false (cable_produced "c-dead");
  (* The person's MCP tool masc_my_patch_jacks names its jacks from the same
     reading (RFC a-persons-patch-reaches-their-own-keepers 2.5). *)
  let module Offered = Masc.Patchbay_offered_jacks in
  let module In_jacks = Masc.Patchbay_offered_in_jacks in
  let offer =
    let caller = Masc_test_deps.operator_caller () in
    Offered.load ~config
      ~access:(Masc.Patchbay_caller.read_access caller)
      ~reader:(Masc.Keeper_access.Caller caller)
  in
  Alcotest.(check (list (pair string bool)))
    "the snapshot's out jacks are the offer's, in order"
    (List.map
       (fun (view : Offered.out_jack_view) ->
         (Patchbay_first_class.out_jack_to_string view.jack, view.produced))
       offer.out_jacks)
    (List.map
       (fun row -> (gql_string (gql_member "jack" row), gql_bool (gql_member "produced" row)))
       out_jacks);
  let jacks_at address =
    match Patchbay_first_class.parse_module_addr address with
    | Error reason -> Alcotest.fail reason
    | Ok target -> (
        match In_jacks.jacks_at offer target with
        | Some jacks -> jacks
        | None -> Alcotest.failf "%s is not offered" address)
  in
  let in_jacks address =
    List.map
      (fun (view : In_jacks.in_jack_view) ->
        ( Patchbay_first_class.in_jack_to_string view.in_jack,
          match view.authority with
          | Patchbay_first_class.Any_patch -> "any patch"
          | Patchbay_first_class.Vouching_patch -> "a patch that vouches for the Keeper"
          | Patchbay_first_class.Operator_patch -> "an operator's patch" ))
      (jacks_at address).In_jacks.in_jacks
  in
  Alcotest.(check (list (pair string string)))
    "a Keeper takes an event from anyone, and its guest path from a patch that vouches for it"
    [
      ("keeper:alice.in.inbox", "any patch");
      ("keeper:alice.in.connector_turn", "a patch that vouches for the Keeper");
      ("keeper:alice.in.connector_reply", "a patch that vouches for the Keeper");
    ]
    (in_jacks "keeper:alice");
  Alcotest.(check (option string))
    "a group's dispatch is an in jack" (Some "any patch")
    (List.assoc_opt "group:reviewers.in.dispatch_one" (in_jacks "group:reviewers"));
  match (jacks_at "group:reviewers").In_jacks.in_jack_forms with
  | [ form ] ->
      let text = In_jacks.in_jack_form_to_string form in
      Alcotest.(check string)
        "the group's quorum is a form" "group:reviewers.in.quorum:<k>" text;
      let filled =
        match String.split_on_char '<' text with
        | [ jack; "k>" ] -> jack ^ "3"
        | _ -> Alcotest.failf "no <k> at the end of %s" text
      in
      Alcotest.(check bool)
        "with a number in place of <k>, the grammar reads that quorum of the group"
        true
        (match Patchbay_first_class.parse_in_jack filled with
         | Ok
             {
               Patchbay_first_class.target = Patchbay_first_class.Mod_group group;
               port = Patchbay_first_class.In_group_quorum 3;
             } ->
             String.equal (Patchbay_first_class.slug_to_string group) "reviewers"
         | Ok _ | Error _ -> false)
  | forms ->
      Alcotest.failf "one form for the one group, got %s"
        (String.concat ", " (List.map In_jacks.in_jack_form_to_string forms))

(* Query.keeperCheckpoints, keeperPromptCaptures, keeperToolCalls and
   keeperToolCallsByExecutionIds answer one Keeper's private records, as the GET
   reads of the same records do. Those REST reads ask the caller's private-read
   right for that Keeper and no stronger capability, so these fields declare
   CanReadState and leave the Keeper to the resolver's read judge. A caller with
   no judge is refused, not answered with an empty page, and a judge that
   refuses the Keeper refuses the read for an Admin and a Worker alike. *)
let test_keeper_private_reads_declare_read_state_and_judge_the_keeper () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let queries keeper =
    [ ( "keeperToolCalls"
      , Printf.sprintf "{ keeperToolCalls(keeper: \"%s\") { count } }" keeper )
    ; ( "keeperToolCallsByExecutionIds"
      , Printf.sprintf
          "{ keeperToolCallsByExecutionIds(keeper: \"%s\", executionIds: \
           [\"e1\"]) { tool } }"
          keeper )
    ; ( "keeperCheckpoints"
      , Printf.sprintf "{ keeperCheckpoints(keeper: \"%s\") { keeper } }" keeper )
    ; ( "keeperPromptCaptures"
      , Printf.sprintf "{ keeperPromptCaptures(keeper: \"%s\") { keeper } }"
          keeper )
    ]
  in
  List.iter
    (fun (field_name, _) ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name ^ " as CanReadState")
        true
        (List.exists
           (fun (parent, field, perm) ->
             parent = "Query"
             && field = field_name
             && perm = Graphql_api.Holds Masc_domain.CanReadState)
           Graphql_api.field_permissions))
    (queries "alpha");
  let errors_of ?reads_keeper ~caller query =
    let response =
      Graphql_api.handle_query ~config ~caller ?reads_keeper ~query ()
    in
    Yojson.Safe.from_string response.body |> member "errors" |> to_list
  in
  let message_of_error err = err |> member "message" |> to_string in
  let code_of_error err =
    match err |> member "extensions" with
    | `Null -> None
    | ext -> ext |> member "code" |> to_string_option
  in
  List.iter
    (fun caller ->
      List.iter
        (fun (field_name, query) ->
          Alcotest.(check (list string))
            (field_name ^ ": a caller with no Keeper read judge is refused")
            [ "Keeper read judge is not configured" ]
            (List.map message_of_error (errors_of ~caller query)))
        (queries "alpha");
      List.iter
        (fun (field_name, query) ->
          let errors =
            errors_of ~reads_keeper:(fun _ -> false) ~caller query
          in
          Alcotest.(check (list string))
            (field_name ^ ": a judge that refuses the Keeper refuses the read")
            [ "caller is not authorized for this Keeper" ]
            (List.map message_of_error errors);
          Alcotest.(check (list (option string)))
            (field_name ^ ": the refusal carries FORBIDDEN")
            [ Some "FORBIDDEN" ]
            (List.map code_of_error errors))
        (queries "unshared-keeper"))
    [ make_admin_caller ~narrowing:Auth.Unnarrowed ()
    ; make_worker_caller ~narrowing:Auth.Unnarrowed ()
    ];
  (* A Player holds no CanReadState, so the capability gate refuses it even
     when the Keeper read judge would admit the Keeper. *)
  let player =
    { (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.role = Masc_domain.Player
    }
  in
  List.iter
    (fun (field_name, query) ->
      Alcotest.(check (list (option string)))
        (field_name ^ ": a Player is refused before the Keeper is judged")
        [ Some "FORBIDDEN" ]
        (List.map code_of_error
           (errors_of ~reads_keeper:(fun _ -> true) ~caller:player query)))
    (queries "alpha")

(* Query.keeperFailedTurns reads the failed turns behind a Pulse chip from
   each Keeper's decision logs, the rotated one included. It keeps only
   [outcome = "error"] turn rows that wrote a cause, counts the rows it could
   not read and the failed rows without a cause, and counts a requested Keeper
   the caller may not read instead of leaving it out. *)
let test_keeper_failed_turns_reads_causes_from_decision_logs () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let now = Unix.gettimeofday () in
  let row ?cause ?(event = "turn") ?(path = Some "autonomous_cycle") ?trace_id ?turn_id
      ?runtime ?error ~outcome ago =
    let opt name f = function Some v -> [ (name, f v) ] | None -> [] in
    Yojson.Safe.to_string
      (`Assoc
         ([ ("event", `String event)
          ; ("ts_unix", `Float (now -. ago))
          ; ("outcome", `String outcome)
          ]
          @ opt "execution_path" (fun p -> `String p) path
          @ opt "failure_cause" (fun c -> `String c) cause
          @ opt "trace_id" (fun t -> `String t) trace_id
          @ opt "turn_id" (fun t -> `Int t) turn_id
          @ opt "provider_context"
              (fun r -> `Assoc [ ("executed_runtime_id", `String r) ])
              runtime
          @ opt "error" (fun e -> `String e) error))
  in
  let two_days = 2. *. 86_400. in
  let write path lines =
    mkdir_p (Filename.dirname path);
    write_raw path (String.concat "\n" lines ^ "\n")
  in
  let log name = Masc.Keeper_types_support.keeper_decision_log_path config name in
  (* Oldest first, as the log is appended. *)
  write (log "alpha")
    [ row ~outcome:"error" ~cause:"timed_out" two_days
    ; row ~outcome:"rested" ~cause:"rate_limited" 400.
    ; row ~event:"tool_exec" ~outcome:"error" 300.
    ; row ~outcome:"success" 240.
    ; row ~outcome:"error" ~cause:"made_up" 180.
    ; "not json"
    ; "42"
    ; row ~outcome:"error" ~cause:"rate_limited" ~path:None 150.
    ; row ~outcome:"error" 120.
    ; row ~outcome:"error" ~cause:"rate_limited" ~trace_id:"t1" ~turn_id:3
        ~runtime:"rt-a" ~error:"429 Too Many Requests" 60.
    ];
  write (log "beta" ^ ".1")
    [ row ~outcome:"success" two_days
    ; row ~outcome:"error" ~cause:"timed_out" 3600.
    ];
  write (log "beta") [ row ~outcome:"error" ~cause:"network" 30. ];
  (* The live Pulse of alpha counts two failures; gamma's, hidden from the
     caller, is not added. *)
  List.iter
    (fun (keeper_name, outcome) ->
      Masc.Keeper_turn_pulse.record ~base_path:config.base_path ~keeper_name
        ~at:(now -. 10.) outcome)
    [ ("alpha", Masc.Keeper_turn_pulse.Turn_failed)
    ; ("alpha", Masc.Keeper_turn_pulse.Turn_failed)
    ; ("alpha", Masc.Keeper_turn_pulse.Turn_ok)
    ; ("gamma", Masc.Keeper_turn_pulse.Turn_failed)
    ];
  let response =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper:(fun keeper -> keeper <> "gamma")
      ~query:
        "{ keeperFailedTurns(keepers: [\"alpha\", \"beta\", \"gamma\", \"alpha\"]) \
         { windowStart turns { keeper traceId turnId cause executedRuntimeId error } \
         unreadableRows failedRowsWithoutCause pulseFailedTurns \
         knownSince { keeper knownSince } \
         hiddenKeepers } }"
      ()
  in
  let after = Unix.gettimeofday () in
  let json = Yojson.Safe.from_string response.body in
  Alcotest.(check bool) "no errors" true (json |> member "errors" = `Null);
  let answer = json |> member "data" |> member "keeperFailedTurns" in
  let turns = answer |> member "turns" |> to_list in
  Alcotest.(check (list (pair string string)))
    "failed turns with a cause, newest first, the rotated log included"
    [ ("beta", "NETWORK"); ("alpha", "RATE_LIMITED"); ("beta", "TIMED_OUT") ]
    (List.map
       (fun t ->
         (t |> member "keeper" |> to_string, t |> member "cause" |> to_string))
       turns);
  let alpha = List.nth turns 1 in
  Alcotest.(check (option string)) "traceId" (Some "t1")
    (alpha |> member "traceId" |> to_string_option);
  Alcotest.(check (option int)) "turnId" (Some 3)
    (alpha |> member "turnId" |> to_int_option);
  Alcotest.(check (option string)) "executedRuntimeId" (Some "rt-a")
    (alpha |> member "executedRuntimeId" |> to_string_option);
  Alcotest.(check (option string)) "error" (Some "429 Too Many Requests")
    (alpha |> member "error" |> to_string_option);
  Alcotest.(check int)
    "a line that is not JSON, one that is not an object, a row without an \
     execution path: the chip counts none of them"
    3
    (answer |> member "unreadableRows" |> to_int);
  Alcotest.(check int) "failed rows without a cause or with one this build does not know" 2
    (answer |> member "failedRowsWithoutCause" |> to_int);
  Alcotest.(check int) "the live Pulse failures of the Keepers read, at the same moment" 2
    (answer |> member "pulseFailedTurns" |> to_int);
  Alcotest.(check int) "gamma is counted, not left out" 1
    (answer |> member "hiddenKeepers" |> to_int);
  let window_start = answer |> member "windowStart" |> to_number in
  Alcotest.(check (list (pair string (float 0.))))
    "both logs reach back past the window start"
    [ ("alpha", window_start); ("beta", window_start) ]
    (List.map
       (fun k ->
         (k |> member "keeper" |> to_string, k |> member "knownSince" |> to_number))
       (answer |> member "knownSince" |> to_list));
  Alcotest.(check bool) "the window is the chip's 48 half-hour slots" true
    (Float.rem window_start 1800. = 0.
     && window_start > now -. 86_400.
     && window_start <= after -. 84_600.)

let test_worker_reads_admitted_keeper_records () =
  let module Log = Masc.Keeper_tool_call_log in
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let keeper = "alpha" in
  Masc_test_deps.declare_fixture_keeper ~base_path
    ~sandbox_profile:(Some Masc.Keeper_types_profile.Docker) ~sandbox_image:"base" keeper;
  let meta =
    ok_or_fail "Keeper fixture"
      (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper ]))
  in
  ok_or_fail "Keeper snapshot" (Masc.Keeper_meta_store.replace_snapshot config meta);
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  Masc.Keeper_prompt_capture.write ~config ~keeper ~trace_id ~absolute_turn:1
    ~ordinary_memory_ids:None ~blocks:[] ~assembled:None ~system_prompt:None;
  Fun.protect
    ~finally:(fun () ->
      Option.iter (fun ledger_dir -> Keeper_tool_call_index.forget_for_ledger ~ledger_dir)
        (Log.store_dir ());
      Log.reset_for_testing ())
  @@ fun () ->
  Log.init ~base_path ();
  let log =
    match Log.current_log_path () with
    | Some path -> path
    | None -> Alcotest.fail "no tool call ledger"
  in
  mkdir_p (Filename.dirname log);
  Test_file_fixture.append_bytes log
    "{\"keeper\":\"alpha\",\"tool\":\"Read\",\"execution_id\":\"e1\",\"ts\":1700.5}\n";
  let caller = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let query = {|
    {
      keeperCheckpoints(keeper: "alpha") { keeper traceId }
      keeperPromptCaptures(keeper: "alpha") { entries { traceId } }
      keeperToolCalls(keeper: "alpha") { calls { tool } }
      keeperToolCallsByExecutionIds(keeper: "alpha", executionIds: ["e1"]) { tool }
    }
  |} in
  let response =
    Graphql_api.handle_query ~config ~caller ~reads_keeper:(String.equal keeper) ~query ()
  in
  let json = Yojson.Safe.from_string response.body in
  if response.status <> `OK || member "errors" json <> `Null then
    Alcotest.failf "Worker read failed: %s" response.body;
  let data = member "data" json in
  let checkpoints = member "keeperCheckpoints" data in
  Alcotest.(check string) "checkpoint owner" keeper (member "keeper" checkpoints |> to_string);
  Alcotest.(check string) "checkpoint trace" trace_id
    (member "traceId" checkpoints |> to_string);
  let strings key rows = List.map (fun row -> member key row |> to_string) (to_list rows) in
  Alcotest.(check (list string)) "prompt trace" [ trace_id ]
    (data |> member "keeperPromptCaptures" |> member "entries" |> strings "traceId");
  Alcotest.(check (list string)) "recent calls" [ "Read" ]
    (data |> member "keeperToolCalls" |> member "calls" |> strings "tool");
  Alcotest.(check (list string)) "call by execution id" [ "Read" ]
    (data |> member "keeperToolCallsByExecutionIds" |> strings "tool")

(* Query.keeperLateApprovalAttempts is an operator read. An Admin gets the
   workspace's attempts, a Player is refused. *)
let test_keeper_late_approval_attempts_query () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.keeperLateApprovalAttempts as CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "keeperLateApprovalAttempts"
         && perm = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let listed =
    exec_ok ~config ~caller:admin
      "{ keeperLateApprovalAttempts { __typename ... on \
       KeeperLateApprovalAttempts { attempts { consumeId } } } }"
    |> member "data" |> member "keeperLateApprovalAttempts"
  in
  Alcotest.(check string)
    "an Admin gets the attempts member" "KeeperLateApprovalAttempts"
    (listed |> member "__typename" |> to_string);
  Alcotest.(check int)
    "a fresh store has no uncertain attempt" 0
    (listed |> member "attempts" |> to_list |> List.length);
  let player =
    { (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.role = Masc_domain.Player }
  in
  let denied =
    exec_ok ~config ~caller:player
      "{ keeperLateApprovalAttempts { __typename } }"
  in
  Alcotest.(check bool)
    "a Player is refused" true
    (List.length (denied |> member "errors" |> to_list) >= 1)

(* A cable's two ends and every offered out jack carry the grammar's own
   parse, so the dashboard reads the module, port and argument instead of
   splitting [fromJack] and [toJack]. *)
let test_patchbay_jack_parts () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let patches_dir = Filename.concat config_root "patches" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p groups_dir;
  mkdir_p patches_dir;
  mkdir_p keepers_dir;
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "alice.toml")
    "[keeper]\nname = \"alice\"\ngroup = \"reviewers\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat patches_dir "goal-quorum.toml")
    "[patch]\nname = \"Goal Quorum\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-goal\"\nfrom = \"goal:g-1.out.executing\"\n\
     to = \"group:reviewers.in.quorum:2\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-inbox\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alice.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let snap =
    exec_ok ~config ~allow_mutations:false
      {|{
          patchbay {
            outJacks {
              jack
              parts { module { kind address name runId installationId } port argument }
            }
            refusedPatches { idOrFile reason detail }
            patches {
              id
              cables {
                id
                from { module { kind address name runId installationId } port argument }
                to { module { kind address name runId installationId } port argument quorum }
              }
            }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbay"
  in
  let cables =
    match
      List.find_opt
        (fun p -> String.equal (gql_string (gql_member "id" p)) "goal-quorum")
        (gql_list (gql_member "patches" snap))
    with
    | Some p -> gql_list (gql_member "cables" p)
    | None ->
        Alcotest.failf "patch goal-quorum not loaded; refused: %s"
          (Yojson.Safe.to_string (gql_member "refusedPatches" snap))
  in
  let cable cid =
    List.find (fun c -> String.equal (gql_string (gql_member "id" c)) cid) cables
  in
  let check_module ~what ~kind ~address ?name m =
    Alcotest.(check string) (what ^ " kind") kind (gql_string (gql_member "kind" m));
    Alcotest.(check string)
      (what ^ " address") address
      (gql_string (gql_member "address" m));
    Alcotest.(check (option string))
      (what ^ " name") name
      (gql_string_opt (gql_member "name" m));
    Alcotest.(check (option string))
      (what ^ " runId") None
      (gql_string_opt (gql_member "runId" m));
    Alcotest.(check (option string))
      (what ^ " installationId") None
      (gql_string_opt (gql_member "installationId" m))
  in
  let goal_from = gql_member "from" (cable "c-goal") in
  check_module ~what:"c-goal from" ~kind:"GOAL" ~address:"goal:g-1" ~name:"g-1"
    (gql_member "module" goal_from);
  Alcotest.(check string)
    "c-goal from port" "GOAL_EXECUTING"
    (gql_string (gql_member "port" goal_from));
  Alcotest.(check (option string))
    "c-goal from argument" None
    (gql_string_opt (gql_member "argument" goal_from));
  let goal_to = gql_member "to" (cable "c-goal") in
  check_module ~what:"c-goal to" ~kind:"GROUP" ~address:"group:reviewers"
    ~name:"reviewers" (gql_member "module" goal_to);
  Alcotest.(check string)
    "c-goal to port" "GROUP_QUORUM"
    (gql_string (gql_member "port" goal_to));
  Alcotest.(check int) "c-goal to quorum" 2 (gql_int (gql_member "quorum" goal_to));
  let inbox_from = gql_member "from" (cable "c-inbox") in
  check_module ~what:"c-inbox from" ~kind:"TASKS" ~address:"domain:tasks"
    (gql_member "module" inbox_from);
  Alcotest.(check string)
    "c-inbox from port" "TASK_SUBMITTED"
    (gql_string (gql_member "port" inbox_from));
  let inbox_to = gql_member "to" (cable "c-inbox") in
  check_module ~what:"c-inbox to" ~kind:"KEEPER" ~address:"keeper:alice"
    ~name:"alice" (gql_member "module" inbox_to);
  Alcotest.(check string)
    "c-inbox to port" "KEEPER_INBOX"
    (gql_string (gql_member "port" inbox_to));
  Alcotest.(check bool)
    "c-inbox to quorum" true
    (gql_member "quorum" inbox_to = `Null);
  (* Every offered out jack: the parts are the grammar's parse of [jack]. *)
  let out_jacks = gql_list (gql_member "outJacks" snap) in
  Alcotest.(check bool) "outJacks offered" true (out_jacks <> []);
  List.iter
    (fun row ->
      let raw = gql_string (gql_member "jack" row) in
      let parts = gql_member "parts" row in
      let m = gql_member "module" parts in
      match Patchbay_first_class.parse_out_jack raw with
      | Error e -> Alcotest.failf "offered %s does not parse: %s" raw e
      | Ok jack ->
          let module P = Masc.Graphql_patchbay_jack_parts in
          Alcotest.(check string)
            (raw ^ " kind")
            (P.module_kind_name (P.module_kind_of_addr jack.Patchbay_first_class.owner))
            (gql_string (gql_member "kind" m));
          Alcotest.(check string)
            (raw ^ " address")
            (Patchbay_first_class.module_addr_to_string jack.Patchbay_first_class.owner)
            (gql_string (gql_member "address" m));
          Alcotest.(check (option string))
            (raw ^ " name") (P.module_name jack.Patchbay_first_class.owner)
            (gql_string_opt (gql_member "name" m));
          Alcotest.(check string)
            (raw ^ " port")
            (P.out_port_kind_name (P.out_port_kind jack.Patchbay_first_class.port))
            (gql_string (gql_member "port" parts));
          Alcotest.(check (option string))
            (raw ^ " argument")
            (P.out_port_argument jack.Patchbay_first_class.port)
            (gql_string_opt (gql_member "argument" parts)))
    out_jacks

let test_http_envelope_validated_doc_cache_and_workspace_memory_invalidation () =
  with_workspace (fun ~base_path ~config ->
    let caller = Masc_test_deps.operator_caller () in
    let ok_res =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:"{ __typename }" ()
    in
    Alcotest.(check bool) "ok_res status OK" true (ok_res.http_status = `OK);
    Alcotest.(check bool) "ok_res has_data" true ok_res.has_data;
    Alcotest.(check bool) "ok_res has_errors false" false ok_res.has_errors;
    (match ok_res.http_payload with
     | Graphql_api.Response_json _ -> ()
     | Graphql_api.Response_error_body _ | Graphql_api.Response_preencoded _ ->
         Alcotest.fail "expected Response_json");
    let bad_res =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:"{ nonexistentField }" ()
    in
    Alcotest.(check bool) "bad_res status Bad_request" true (bad_res.http_status = `Bad_request);
    Alcotest.(check bool) "bad_res has_data false" false bad_res.has_data;
    Alcotest.(check bool) "bad_res has_errors true" true bad_res.has_errors;
    (* Caching a mutation under allow_mutations:true must never bypass GET allow_mutations:false. *)
    let mut_query =
      "mutation { deletePatch(id: \"nonexistent\") { __typename } }"
    in
    let post_mut =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:true
        ~query:mut_query ()
    in
    Alcotest.(check bool) "POST mutation executes" true (post_mut.http_status = `OK);
    let get_mut =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:mut_query ()
    in
    Alcotest.(check bool) "GET mutation still refused" true (get_mut.http_status = `Bad_request);
    Alcotest.(check bool) "GET mutation has_errors" true get_mut.has_errors;
    (* Workspace memory cache serves cached snapshot until invalidated.
       Ensure the configured keepers directory exists so discovery succeeds
       and the observed snapshot is eligible for caching. *)
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    mkdir_p keepers_dir;
    let ctx_q =
      "{ workspaceMemoryContext { generatedAt discovery { __typename ... on \
       WorkspaceMemoryContextDiscovered { keepers { keeperId } } } } }"
    in
    let r1 =
      Graphql_api.handle_query ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
    in
    Alcotest.(check bool) "workspaceMemoryContext initial OK" true (r1.status = `OK);
    let d1 =
      Yojson.Safe.from_string r1.body
      |> gql_member "data" |> gql_member "workspaceMemoryContext"
      |> gql_member "discovery"
    in
    Alcotest.(check string) "initial discovery succeeded"
      "WorkspaceMemoryContextDiscovered" (gql_string (gql_member "__typename" d1));
    Alcotest.(check int) "initial keeper count is 0" 0
      (List.length (gql_list (gql_member "keepers" d1)));
    (* Mutate keepers dir on disk; cached hit still returns the pre-mutation snapshot. *)
    write_raw (Filename.concat keepers_dir "alpha.toml") "";
    let r2 =
      Graphql_api.handle_query ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
    in
    Alcotest.(check string) "workspaceMemoryContext cached hit" r1.body r2.body;
    Graphql_api.invalidate_workspace_memory_cache ~base_path ();
    let r3 =
      Graphql_api.handle_query ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
    in
    Alcotest.(check bool) "workspaceMemoryContext post-invalidation OK" true
      (r3.status = `OK);
    let d3 =
      Yojson.Safe.from_string r3.body
      |> gql_member "data" |> gql_member "workspaceMemoryContext"
      |> gql_member "discovery"
    in
    Alcotest.(check string) "post-invalidation discovery succeeded"
      "WorkspaceMemoryContextDiscovered" (gql_string (gql_member "__typename" d3));
    let keeper_ids =
      gql_list (gql_member "keepers" d3)
      |> List.map (fun k -> gql_string (gql_member "keeperId" k))
    in
    Alcotest.(check (list string)) "post-invalidation observes new keeper"
      [ "alpha" ] keeper_ids)

let test_response_cache_fastpath_authz_invalidation_and_exclusions () =
  with_workspace (fun ~base_path ~config ->
    Graphql_api.For_testing.clear_response_cache ();
    let caller = Masc_test_deps.operator_caller () in
    let ps_id =
      id_or_fail "ps_id"
        (Authz_types.Permission_set_id.of_string "ps-response-cache-no-read")
    in
    let denied_caller =
      make_worker_caller
        ~narrowing:
          (Auth.Narrowed_by
             {
               permission_set_id = ps_id;
               name = "tasks-write-only";
               permissions =
                 Authz_permission_set_event.Permissions.of_list
                   [ Masc_domain.CanAddTask ];
             })
        ()
    in
    let expect_preencoded label (res : Graphql_api.http_response) =
      Alcotest.(check bool) (label ^ " status OK") true (res.http_status = `OK);
      Alcotest.(check bool) (label ^ " has_data") true res.has_data;
      Alcotest.(check bool) (label ^ " has_errors false") false res.has_errors;
      match res.http_payload with
      | Graphql_api.Response_preencoded p ->
          Alcotest.(check string)
            (label ^ " etag matches weak_etag_value")
            (Masc.Http_server_eio.Response.weak_etag_value p.body)
            p.etag;
          Alcotest.(check bool)
            (label ^ " digest matches body")
            true
            (String.equal p.digest (Digest.string p.body));
          p
      | Graphql_api.Response_json _ | Graphql_api.Response_error_body _ ->
          Alcotest.fail (label ^ ": expected Response_preencoded")
    in
    let expect_json_payload label (res : Graphql_api.http_response) =
      match res.http_payload with
      | Graphql_api.Response_json j -> j
      | Graphql_api.Response_preencoded _ | Graphql_api.Response_error_body _ ->
          Alcotest.fail (label ^ ": expected Response_json")
    in
    (* 1. workspaceMemoryContext: fill -> hit -> denied caller refused -> invalidation refreshes. *)
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    mkdir_p keepers_dir;
    let ctx_q =
      "{ workspaceMemoryContext { generatedAt discovery { __typename ... on \
       WorkspaceMemoryContextDiscovered { keepers { keeperId } } } } }"
    in
    let hits0 = Graphql_api.For_testing.response_cache_hit_count () in
    let ctx1 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
      |> expect_preencoded "workspaceMemoryContext fill"
    in
    Alcotest.(check int) "fill does not count as hit" hits0
      (Graphql_api.For_testing.response_cache_hit_count ());
    let ctx2 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
      |> expect_preencoded "workspaceMemoryContext hit"
    in
    Alcotest.(check int) "second call hits response cache" (hits0 + 1)
      (Graphql_api.For_testing.response_cache_hit_count ());
    Alcotest.(check string) "cached body identical" ctx1.body ctx2.body;
    Alcotest.(check string) "cached etag identical" ctx1.etag ctx2.etag;
    let denied_ctx =
      Graphql_api.handle_query_http ~config ~caller:denied_caller
        ~allow_mutations:false ~query:ctx_q ()
    in
    Alcotest.(check bool) "denied caller gets GraphQL errors" true
      denied_ctx.has_errors;
    ignore (expect_json_payload "denied workspaceMemoryContext" denied_ctx);
    Alcotest.(check int) "denied caller never hits response cache" (hits0 + 1)
      (Graphql_api.For_testing.response_cache_hit_count ());
    write_raw (Filename.concat keepers_dir "beta.toml") "";
    Graphql_api.invalidate_workspace_memory_cache ~base_path ();
    let ctx3 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:ctx_q ()
      |> expect_preencoded "workspaceMemoryContext post-invalidation"
    in
    Alcotest.(check int) "invalidation forces cache miss" (hits0 + 1)
      (Graphql_api.For_testing.response_cache_hit_count ());
    let keeper_ids =
      Yojson.Safe.from_string ctx3.body
      |> gql_member "data" |> gql_member "workspaceMemoryContext"
      |> gql_member "discovery" |> gql_member "keepers" |> gql_list
      |> List.map (fun k -> gql_string (gql_member "keeperId" k))
    in
    Alcotest.(check (list string)) "post-invalidation sees beta" [ "beta" ]
      keeper_ids;
    (* 2. workspaceMemoryLedger: fill -> hit -> denied caller refused. *)
    let ledger_q = "{ workspaceMemoryLedger { status ledgerSha256 } }" in
    let hits_l0 = Graphql_api.For_testing.response_cache_hit_count () in
    let l1 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:ledger_q ()
      |> expect_preencoded "workspaceMemoryLedger fill"
    in
    let l2 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:ledger_q ()
      |> expect_preencoded "workspaceMemoryLedger hit"
    in
    Alcotest.(check int) "ledger second call hits" (hits_l0 + 1)
      (Graphql_api.For_testing.response_cache_hit_count ());
    Alcotest.(check string) "ledger body identical" l1.body l2.body;
    let denied_ledger =
      Graphql_api.handle_query_http ~config ~caller:denied_caller
        ~allow_mutations:false ~query:ledger_q ()
    in
    Alcotest.(check bool) "denied ledger caller gets errors" true
      denied_ledger.has_errors;
    Alcotest.(check int) "denied ledger never hits" (hits_l0 + 1)
      (Graphql_api.For_testing.response_cache_hit_count ());
    (* 3. harnessHealth: variables isolation, invalid-date non-caching, invalidation. *)
    let hh_q =
      "query HarnessQ($since: String) { harnessHealth(since: $since) { \
       generatedAt scopeNote overview { evaluatorStatus } } }"
    in
    let vars_jan = `Assoc [ ("since", `String "2026-01-01") ] in
    let vars_feb = `Assoc [ ("since", `String "2026-02-01") ] in
    let vars_bad = `Assoc [ ("since", `String "not-a-date") ] in
    let hits_h0 = Graphql_api.For_testing.response_cache_hit_count () in
    let h1 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~variables_json:vars_jan ~query:hh_q ()
      |> expect_preencoded "harnessHealth jan fill"
    in
    let h2 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~variables_json:vars_jan ~query:hh_q ()
      |> expect_preencoded "harnessHealth jan hit"
    in
    Alcotest.(check int) "harnessHealth jan hit increments" (hits_h0 + 1)
      (Graphql_api.For_testing.response_cache_hit_count ());
    Alcotest.(check string) "harnessHealth jan body identical" h1.body h2.body;
    ignore
      (Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
         ~variables_json:vars_feb ~query:hh_q ()
       |> expect_preencoded "harnessHealth feb fill");
    Alcotest.(check int) "harnessHealth feb misses jan entry" (hits_h0 + 1)
      (Graphql_api.For_testing.response_cache_hit_count ());
    ignore
      (Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
         ~variables_json:vars_feb ~query:hh_q ()
       |> expect_preencoded "harnessHealth feb hit");
    Alcotest.(check int) "harnessHealth feb second call hits" (hits_h0 + 2)
      (Graphql_api.For_testing.response_cache_hit_count ());
    let h_err =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~variables_json:vars_bad ~query:hh_q ()
    in
    Alcotest.(check bool) "invalid harnessHealth date has_errors" true
      h_err.has_errors;
    ignore (expect_json_payload "invalid harnessHealth date" h_err);
    let h_err2 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~variables_json:vars_bad ~query:hh_q ()
    in
    Alcotest.(check bool) "repeated invalid harnessHealth date still errors"
      true h_err2.has_errors;
    ignore (expect_json_payload "repeated invalid harnessHealth date" h_err2);
    Alcotest.(check int) "invalid harnessHealth date never hits cache"
      (hits_h0 + 2) (Graphql_api.For_testing.response_cache_hit_count ());
    Graphql_api.invalidate_harness_health_cache ~base_path ();
    ignore
      (Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
         ~variables_json:vars_jan ~query:hh_q ()
       |> expect_preencoded "harnessHealth jan post-invalidation");
    Alcotest.(check int) "harnessHealth invalidation forces miss" (hits_h0 + 2)
      (Graphql_api.For_testing.response_cache_hit_count ());
    (* 4. planning: pure snapshot fields cache; impure Goal fields and
       GoalStoreUnavailable are strictly excluded. *)
    let pure_planning_q =
      "{ planning { __typename ... on PlanningSnapshot { generatedAt goals { \
       id goalId title phase { kind } pushedToOperator } } ... on \
       GoalStoreUnavailable { reason } } }"
    in
    let hits_p0 = Graphql_api.For_testing.response_cache_hit_count () in
    let p1 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:pure_planning_q ()
      |> expect_preencoded "pure planning fill"
    in
    let p2 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:pure_planning_q ()
      |> expect_preencoded "pure planning hit"
    in
    Alcotest.(check int) "pure planning second call hits" (hits_p0 + 1)
      (Graphql_api.For_testing.response_cache_hit_count ());
    Alcotest.(check string) "pure planning body identical" p1.body p2.body;
    let denied_planning =
      Graphql_api.handle_query_http ~config ~caller:denied_caller
        ~allow_mutations:false ~query:pure_planning_q ()
    in
    Alcotest.(check bool) "denied planning caller gets errors" true
      denied_planning.has_errors;
    Alcotest.(check int) "denied planning never hits" (hits_p0 + 1)
      (Graphql_api.For_testing.response_cache_hit_count ());
    let impure_planning_q =
      "{ planning { __typename ... on PlanningSnapshot { goals { id \
       criterionReview { __typename } } } } }"
    in
    let imp1 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:impure_planning_q ()
    in
    ignore (expect_json_payload "impure planning first" imp1);
    let imp2 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:impure_planning_q ()
    in
    ignore (expect_json_payload "impure planning second" imp2);
    Alcotest.(check int) "impure planning never hits response cache"
      (hits_p0 + 1) (Graphql_api.For_testing.response_cache_hit_count ());
    (* Corrupt goals.json -> GoalStoreUnavailable must never be cached. *)
    write_raw (Goal_store.goals_path config) "{not valid json";
    Graphql_api.invalidate_planning_cache ~base_path ();
    let unavail1 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:pure_planning_q ()
    in
    ignore (expect_json_payload "corrupt planning first" unavail1);
    let unavail2 =
      Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false
        ~query:pure_planning_q ()
    in
    ignore (expect_json_payload "corrupt planning second" unavail2);
    Alcotest.(check int) "GoalStoreUnavailable never hits response cache"
      (hits_p0 + 1) (Graphql_api.For_testing.response_cache_hit_count ()))

let test_forbidden_extensions_code_and_non_permission_failures () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let first_error json =
    match json |> member "errors" |> to_list with
    | err :: _ -> err
    | [] ->
        Alcotest.failf "expected at least one GraphQL error, got %s"
          (Yojson.Safe.to_string json)
  in
  let extension_code err =
    match err |> member "extensions" with
    | `Null -> None
    | ext -> ext |> member "code" |> to_string_option
  in
  let check_forbidden label ?allow_mutations ?reads_keeper ~caller query =
    let resp =
      Graphql_api.handle_query ~config ~caller ?allow_mutations ?reads_keeper
        ~query ()
    in
    Alcotest.(check bool) (label ^ " stays HTTP 200") true (resp.status = `OK);
    let err = first_error (Yojson.Safe.from_string resp.body) in
    Alcotest.(check (option string))
      (label ^ " carries extensions.code = FORBIDDEN")
      (Some "FORBIDDEN") (extension_code err);
    let msg = err |> member "message" |> to_string in
    Alcotest.(check bool)
      (label ^ " preserves non-empty message")
      true (String.length (String.trim msg) > 0);
    msg
  in
  let check_failed_no_extensions label ?reads_keeper ~caller query =
    let resp =
      Graphql_api.handle_query ~config ~caller ?reads_keeper ~query ()
    in
    Alcotest.(check bool) (label ^ " stays HTTP 200") true (resp.status = `OK);
    let err = first_error (Yojson.Safe.from_string resp.body) in
    Alcotest.(check bool)
      (label ^ " omits extensions")
      true
      (err |> member "extensions" = `Null)
  in
  let operator = Masc_test_deps.operator_caller () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let service =
    {
      worker with
      Auth_gate.principal =
        Authz_types.Principal.Service
          (id_or_fail "service_id"
             (Authz_types.Service_id.of_string "svc-gql-forbidden"));
    }
  in
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-no-read-state-ext")
  in
  let narrowed =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "narrowed-no-read";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ];
           })
      ()
  in
  (* 1. Role / capability / principal denials carry extensions.code = "FORBIDDEN".
     Warm the response cache with an authorized caller on planning first so we
     also prove the response-cache fast path never bypasses FORBIDDEN. *)
  let warm_planning =
    Graphql_api.handle_query ~config ~caller:operator ~allow_mutations:false
      ~query:"{ planning { __typename } }" ()
  in
  Alcotest.(check bool) "warm planning succeeds" true (warm_planning.status = `OK);
  ignore
    (check_forbidden "worker on CanAdmin runtimeAccounts" ~caller:worker
       "{ runtimeAccounts { label } }");
  ignore
    (check_forbidden "worker on CanAdmin laneRunsPage" ~caller:worker
       "{ laneRunsPage { count } }");
  ignore
    (check_forbidden "worker on CanAdmin laneRun" ~caller:worker
       "{ laneRun(runId: \"run-1\") { __typename } }");
  ignore
    (check_forbidden "worker on CanAdmin goalCandle" ~caller:worker
       "{ goalCandle(goalId: \"g1\", expectedBasePath: \"/tmp\", expectedMascRoot: \"/tmp/.masc\") { __typename } }");
  ignore
    (check_forbidden "worker on CanAdmin providerUsageHistory" ~caller:worker
       "{ providerUsageHistory { __typename } }");
  ignore
    (check_forbidden "worker on CanAdmin goalConfirmation" ~caller:worker
       "{ goalConfirmation(goalId: \"g1\") { __typename } }");
  ignore
    (check_forbidden "worker on CanAdmin configSchema" ~caller:worker
       "{ configSchema(target: \"runtime\") { __typename } }");
  ignore
    (check_forbidden "player on CanReadState preset" ~caller:player
       "{ preset(name: \"default\") { __typename } }");
  ignore
    (check_forbidden "player on cached planning" ~allow_mutations:false
       ~caller:player "{ planning { __typename } }");
  ignore
    (check_forbidden "narrowed worker on cached planning" ~allow_mutations:false
       ~caller:narrowed "{ planning { __typename } }");
  ignore
    (check_forbidden "service on boardHearths" ~caller:service
       "{ boardHearths { name } }");
  ignore
    (check_forbidden "service on boardSubBoards" ~caller:service
       "{ boardSubBoards { __typename } }");
  ignore
    (check_forbidden "service on publishedArtifacts" ~caller:service
       "{ publishedArtifacts { __typename } }");
  ignore
    (check_forbidden "service on publishedArtifact" ~caller:service
       "{ publishedArtifact(artifactId: \"doc-1\") { __typename } }");
  (* 2. Per-Keeper read denials for an Admin carry extensions.code = "FORBIDDEN". *)
  let deny_all_keepers (_ : string) = false in
  let ck_msg =
    check_forbidden "admin denied on unshared Keeper keeperCheckpoints"
      ~reads_keeper:deny_all_keepers ~caller:operator
      "{ keeperCheckpoints(keeper: \"unshared-keeper\") { keeper } }"
  in
  Alcotest.(check string)
    "keeperCheckpoints denial preserves message"
    "caller is not authorized for this Keeper" ck_msg;
  ignore
    (check_forbidden "admin denied on unshared Keeper keeperBoardAttention"
       ~reads_keeper:deny_all_keepers ~caller:operator
       "{ keeperBoardAttention(keeper: \"unshared-keeper\") { keepers { keeperName } } }");
  ignore
    (check_forbidden "admin denied on unshared Keeper sharedStorageEntries"
       ~reads_keeper:deny_all_keepers ~caller:operator
       "{ sharedStorageEntries(keeperName: \"unshared-keeper\", storage: \"docs\") { storage } }");
  ignore
    (check_forbidden "admin denied on unshared Keeper keeperAsks"
       ~reads_keeper:deny_all_keepers ~caller:operator
       "{ keeperAsks(keeper: \"unshared-keeper\") { __typename } }");
  ignore
    (check_forbidden "admin denied on unshared Keeper memoryDiff"
       ~reads_keeper:deny_all_keepers ~caller:operator
       "{ memoryDiff(scope: KEEPER, keeper: \"unshared-keeper\") { __typename } }");
  (* 3. Misconfiguration, input validation and ordinary store errors omit
     extensions. Only a typed Keeper roster read failure has a separate code. *)
  check_failed_no_extensions "input validation invalid Keeper roster offset"
    ~caller:operator "{ keepers(offset: -1) { total } }";
  check_failed_no_extensions "unconfigured cacheStats reader" ~caller:operator
    "{ cacheStats { entries } }";
  check_failed_no_extensions "unconfigured reads_keeper judge" ~caller:operator
    "{ keeperCheckpoints(keeper: \"alpha\") { keeper } }";
  check_failed_no_extensions "keeper_not_found store error"
    ~reads_keeper:(fun _ -> true) ~caller:operator
    "{ keeperCheckpoints(keeper: \"missing-keeper\") { keeper } }";
  check_failed_no_extensions "input validation blank connector" ~caller:operator
    "{ gateConnectorNames(connector: \"\", scope: CHANNEL) { connectorId } }";
  check_failed_no_extensions "input validation blank preset name" ~caller:operator
    "{ preset(name: \"   \") { __typename } }";
  check_failed_no_extensions "input validation invalid preset name" ~caller:operator
    "{ preset(name: \"../escape\") { __typename } }";
  check_failed_no_extensions "input validation unknown laneId" ~caller:operator
    "{ laneRuns(laneId: \"not_a_real_lane\") { runId } }";
  check_failed_no_extensions "input validation invalid laneRuns cursor" ~caller:operator
    "{ laneRuns(cursor: \"not-base64-cursor\") { runId } }";
  check_failed_no_extensions "input validation blank laneRun runId" ~caller:operator
    "{ laneRun(runId: \"  \") { __typename } }";
  check_failed_no_extensions "input validation blank goalCandle goalId"
    ~caller:operator
    "{ goalCandle(goalId: \"   \", expectedBasePath: \"/tmp\", expectedMascRoot: \"/tmp/.masc\") { __typename } }";
  check_failed_no_extensions "input validation invalid providerUsageHistory days"
    ~caller:operator
    "{ providerUsageHistory(days: 30) { __typename } }";
  check_failed_no_extensions "unconfigured reads_keeper on keeper memoryDiff"
    ~caller:operator
    "{ memoryDiff(scope: KEEPER, keeper: \"alpha\") { __typename } }";
  check_failed_no_extensions "input validation invalid configSchema target"
    ~caller:operator
    "{ configSchema(target: \"bogus\") { __typename } }"

let test_gate_connectors_parity_and_names_cursor_pagination () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let module Slack_stub : Channel_gate_connector.STATUS = struct
    let connector_id = "w2d-slack-stub"
    let display_name = "W2D Slack Stub"
    let channel = "slack"
    let snapshot () : Channel_gate_connector.snapshot =
      { available = true
      ; connected = true
      ; stale = false
      ; error = ""
      ; updated_at = "2026-12-15T00:00:00Z"
      ; bot_token_present = None
      ; credential_source = None
      ; imessage = None
      ; imessage_config = None
      ; runtime =
          Channel_gate_connector.Gateway
            { Channel_gate_connector.state = Channel_gate_connector.Gateway_connected
            ; enabled = true
            ; config_state = Channel_gate_connector.Config_enabled
            ; trigger_policy = "mention_only"
            ; sockets =
                Channel_gate_connector.Keeper_app_sockets
                  { Channel_gate_connector.apps =
                      [ { Channel_gate_connector.keeper_name = "k-alpha"
                        ; phase = Channel_gate_connector.Slack_app_open
                        ; connected = true
                        ; gateway_state = Channel_gate_connector.Gateway_connected
                        ; bot_user_id = Some "U123"
                        ; bot_name = Some "alpha"
                        ; workspace_id = Some "T123"
                        ; workspace_name = None
                        ; error = None
                        ; granted_scopes = None
                        } ]
                  ; stray_files = []
                  ; folder_error = None
                  }
            }
      ; details = []
      }
    let status_json () =
      Channel_gate_connector.snapshot_status_json ~channel (snapshot ())
    let connected () = true
  end in
  let module Imessage_stub : Channel_gate_connector.ROWS = struct
    let connector_id = "w2d-imessage-stub"
    let display_name = "W2D iMessage Stub"
    let channel = "imessage"
    let snapshot () : Channel_gate_connector.snapshot =
      { available = false
      ; connected = false
      ; stale = false
      ; error = "disabled"
      ; updated_at = "2026-12-15T00:00:00Z"
      ; bot_token_present = None
      ; credential_source = None
      ; imessage =
          Some
            { Channel_gate_connector.poll_state =
                Channel_gate_connector.Imessage_polling
            ; reply_mode = Channel_gate_connector.Imessage_self_chat
            ; self_chat_guid = "iMessage;-;***1234"
            ; cursor_rowid = 42
            ; chat_db_readable = true
            }
      ; imessage_config =
          Some
            { Channel_gate_connector.reply_mode = "self-chat"
            ; poll_interval_sec =
                Result.to_option (Env_config_imessage.Poll_interval.of_seconds 2.5)
            ; chat_db_path = "/tmp/chat.db"
            ; self_chat_guid = "iMessage;-;***1234"
            ; self_chat_guid_configured = true
            ; cursor_path = "/tmp/cursor"
            }
      ; runtime = Channel_gate_connector.Polling (Config_invalid "invalid polling settings")
      ; details = []
      }
    let rows ?(audit_limit = 10) () : Channel_gate_connector.rows =
      ignore audit_limit;
      { binding_read = Ok []
      ; target_rows = Channel_gate_connector.Channel_rows
      ; binding_store_path = ""
      ; audit_path = ""
      ; recent_audit = []
      }
    let read ?audit_limit () = (snapshot (), rows ?audit_limit ())
    let status_json () =
      let snapshot, rows = read () in
      Channel_gate_connector.snapshot_status_json ~channel ~rows snapshot
    let bind ~channel_id:_ ~keeper_name:_ ~actor_name:_ = Ok (`Assoc [])
    let unbind ~channel_id:_ ~actor_name:_ = Ok (`Assoc [])
    let unbind_if_keeper ~channel_id:_ ~expected_keeper_name:_ ~actor_name:_ =
      Ok (`Assoc [])
    let bound_channels ~keeper_name:_ = Ok []
    let connected () = false
  end in
  Channel_gate_connector.register (module Slack_stub);
  Channel_gate_connector.register_rows (module Imessage_stub);
  let res =
    exec_ok ~config
      {|{
          gateConnectors {
            connectorId
            displayName
            channel
            connected
            enabled
            configState { state reason }
            botTokenPresent
            credentialSource
            bindingShape
            bindings { __typename }
            gateway {
              enabled
              botTokenPresent
              lastReadyAt
              slackApps { apps { keeperName phase connected workspaceId } }
            }
            imessageConfig { replyMode pollIntervalSec selfChatGuidConfigured }
            imessage { pollState replyMode cursorRowid chatDbReadable }
          }
        }|}
  in
  let connectors = res |> member "data" |> member "gateConnectors" |> to_list in
  let find_conn id =
    List.find (fun c -> c |> member "connectorId" |> to_string = id) connectors
  in
  let slack = find_conn "w2d-slack-stub" in
  Alcotest.(check string) "slack channel" "slack" (slack |> member "channel" |> to_string);
  Alcotest.(check bool) "slack connected" true (slack |> member "connected" |> to_bool);
  Alcotest.(check bool) "slack enabled" true (slack |> member "enabled" |> to_bool);
  let is_null field json = json |> member field = `Null in
  Alcotest.(check bool) "slack botTokenPresent is null" true
    (is_null "botTokenPresent" slack);
  Alcotest.(check bool) "slack credentialSource is null" true
    (is_null "credentialSource" slack);
  Alcotest.(check bool) "slack keeps no bindings" true (is_null "bindings" slack);
  Alcotest.(check bool) "slack bindingShape is null" true
    (is_null "bindingShape" slack);
  let gateway = slack |> member "gateway" in
  Alcotest.(check bool) "slack gateway.enabled" true
    (gateway |> member "enabled" |> to_bool);
  Alcotest.(check bool) "slack gateway names no one bot token" true
    (is_null "botTokenPresent" gateway);
  Alcotest.(check bool) "slack gateway has no one ready time" true
    (is_null "lastReadyAt" gateway);
  (match gateway |> member "slackApps" |> member "apps" |> to_list with
   | [ app ] ->
     Alcotest.(check string) "slack app keeperName" "k-alpha"
       (app |> member "keeperName" |> to_string);
     Alcotest.(check string) "slack app phase" "OPEN"
       (app |> member "phase" |> to_string);
     Alcotest.(check string) "slack app workspaceId" "T123"
       (app |> member "workspaceId" |> to_string)
   | apps -> Alcotest.failf "expected one Slack app row, got %d" (List.length apps));
  let imsg = find_conn "w2d-imessage-stub" in
  Alcotest.(check string) "imessage bindings read" "GateConnectorBindingsRead"
    (imsg |> member "bindings" |> member "__typename" |> to_string);
  Alcotest.(check string) "imessage channel" "imessage" (imsg |> member "channel" |> to_string);
  Alcotest.(check bool) "imessage enabled" false (imsg |> member "enabled" |> to_bool);
  Alcotest.(check string) "imessage bindingShape" "CHANNEL_ONLY"
    (imsg |> member "bindingShape" |> to_string);
  Alcotest.(check bool) "imessage chatDbReadable" true
    (imsg |> member "imessage" |> member "chatDbReadable" |> to_bool);
  Alcotest.(check int) "imessage cursorRowid" 42
    (imsg |> member "imessage" |> member "cursorRowid" |> to_int);
  Alcotest.(check string) "polling configuration failure is distinguishable from off" "INVALID"
    (imsg |> member "configState" |> member "state" |> to_string);
  Alcotest.(check string) "polling configuration reason" "invalid polling settings"
    (imsg |> member "configState" |> member "reason" |> to_string);
  Alcotest.(check bool) "imessageConfig selfChatGuidConfigured" true
    (imsg |> member "imessageConfig" |> member "selfChatGuidConfigured" |> to_bool);
  (* Cursor pagination on gateConnectorNames *)
  Masc.Keeper_connector_names.remember_many ~base_dir:base_path
    ~connector:"w2d-slack-stub" ~scope:Masc.Keeper_connector_names.Channel
    [ ("C01", "general"); ("C02", "ops"); ("C03", "random") ];
  let p1 =
    exec_ok ~config
      {|{
          gateConnectorNames(connector: "w2d-slack-stub", scope: CHANNEL, limit: 2) {
            connectorId
            scope
            total
            hasMore
            afterId
            nextAfterId
            mappings { id name }
          }
        }|}
    |> member "data" |> member "gateConnectorNames"
  in
  Alcotest.(check string) "page1 scope" "CHANNEL" (p1 |> member "scope" |> to_string);
  Alcotest.(check int) "page1 total" 3 (p1 |> member "total" |> to_int);
  Alcotest.(check bool) "page1 hasMore" true (p1 |> member "hasMore" |> to_bool);
  Alcotest.(check bool) "page1 afterId is null" true (p1 |> member "afterId" = `Null);
  let next_id = p1 |> member "nextAfterId" |> to_string in
  Alcotest.(check string) "page1 nextAfterId" "C02" next_id;
  let p2 =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("afterId", `String next_id) ])
      {|query NextNames($afterId: String) {
          gateConnectorNames(connector: "w2d-slack-stub", scope: CHANNEL, afterId: $afterId, limit: 2) {
            total
            hasMore
            afterId
            nextAfterId
            mappings { id name }
          }
        }|}
    |> member "data" |> member "gateConnectorNames"
  in
  Alcotest.(check bool) "page2 hasMore" false (p2 |> member "hasMore" |> to_bool);
  Alcotest.(check string) "page2 echoes afterId" "C02" (p2 |> member "afterId" |> to_string);
  let p2_ids =
    p2 |> member "mappings" |> to_list
    |> List.map (fun m -> m |> member "id" |> to_string)
  in
  Alcotest.(check (list string)) "page2 remaining ids" [ "C03" ] p2_ids;
  (* An invited member is a Worker: the list of every Keeper's learned names
     is the operator's (RFC
     the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
     D1). *)
  let member_read =
    exec_ok ~config ~caller:(make_worker_caller ~narrowing:Auth.Unnarrowed ())
      {|{ gateConnectorNames(connector: "w2d-slack-stub", scope: CHANNEL) {
            mappings { id name } } }|}
  in
  Alcotest.(check bool) "a worker gets no names" true
    (member "data" member_read = `Null
     || member "gateConnectorNames" (member "data" member_read) = `Null);
  Alcotest.(check bool) "a worker is refused" true
    (List.length (member "errors" member_read |> to_list) >= 1);
  (* A Keeper's list holds the channels of its own app, not another's. *)
  List.iter
    (fun (keeper_name, channel_id, name) ->
       Masc.Keeper_slack_channel_names.remember ~keeper_name ~channel_id ~name)
    [ ("w2d-desk", "C12", "ops"); ("w2d-desk", "C11", "general"); ("w2d-other", "C13", "private") ];
  let app_channels = {|{ gateSlackAppChannels(keeper: "w2d-desk") { id name } }|} in
  Alcotest.(check (list (pair string string)))
    "the channels of the Keeper's own app, by name"
    [ ("C11", "general"); ("C12", "ops") ]
    (exec_ok ~config app_channels
     |> member "data" |> member "gateSlackAppChannels" |> to_list
     |> List.map (fun row ->
          (row |> member "id" |> to_string, row |> member "name" |> to_string)));
  Alcotest.(check bool) "a worker is refused the app's channels" true
    (List.length
       (exec_ok ~config ~caller:(make_worker_caller ~narrowing:Auth.Unnarrowed ()) app_channels
        |> member "errors" |> to_list)
     >= 1)

let test_preset_detail_query_union_and_cache () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let query =
    {|query PresetDetail($name: String!) {
        preset(name: $name) {
          __typename
          ... on PresetDetailFound {
            directory
            savedSettings { status reason }
            defaultPrompts { status changes { key } }
            promptFiles { key path source }
            preset {
              name
              description
              createdAt
              promptOverrides { key value bytes authoredAgainst templateVariables }
              instructions { keeperFile bytes text }
              assignments { keeper runtime }
              lanes {
                laneId
                enabled
                steps { service model effort thinking ownAccounts request { key valueJson } }
                maxOutputTokens
              }
            }
          }
          ... on PresetDetailNotFound { name }
          ... on PresetDetailUnavailable { name reason }
        }
      }|}
  in
  (* A file in place of the preset store is a failed lookup, not a missing preset. *)
  let blocked_base = Filename.concat base_path "blocked-preset-base" in
  Unix.mkdir blocked_base 0o755;
  let workspace = Filename.concat blocked_base ".masc" in
  Unix.mkdir workspace 0o755;
  let blocked_root = Filename.concat workspace Masc.Prompt_preset.presets_dirname in
  Out_channel.with_open_text blocked_root (fun out -> output_string out "unavailable");
  (match Masc.Prompt_preset.load_detail ~base_path:blocked_base "night-shift" with
   | Masc.Prompt_preset.Preset_unavailable { reason; _ } ->
     Alcotest.(check bool) "preset lookup failure has a reason" true (String.length reason > 0)
   | Masc.Prompt_preset.Preset_loaded _
   | Masc.Prompt_preset.Preset_not_found _
   | Masc.Prompt_preset.Preset_invalid_name _ ->
     Alcotest.fail "failed preset store lookup must be unavailable");
  (* 1. Absent preset -> PresetDetailNotFound *)
  let not_found =
    exec_ok ~config ~variables_json:(`Assoc [ ("name", `String "missing-preset") ]) query
    |> member "data" |> member "preset"
  in
  Alcotest.(check string) "missing preset typename" "PresetDetailNotFound"
    (not_found |> member "__typename" |> to_string);
  Alcotest.(check string) "missing preset name" "missing-preset"
    (not_found |> member "name" |> to_string);
  (* 2. Corrupt preset directory (missing manifest.json) -> PresetDetailUnavailable *)
  let presets_root =
    Filename.concat (Filename.concat base_path ".masc") Masc.Prompt_preset.presets_dirname
  in
  if not (Sys.file_exists presets_root) then Unix.mkdir presets_root 0o755;
  let corrupt_dir = Filename.concat presets_root "corrupt-preset" in
  Unix.mkdir corrupt_dir 0o755;
  let unavail =
    exec_ok ~config ~variables_json:(`Assoc [ ("name", `String "corrupt-preset") ]) query
    |> member "data" |> member "preset"
  in
  Alcotest.(check string) "corrupt preset typename" "PresetDetailUnavailable"
    (unavail |> member "__typename" |> to_string);
  Alcotest.(check bool) "corrupt preset has non-empty reason" true
    (String.length (unavail |> member "reason" |> to_string) > 0);
  (* 3. Valid saved preset and cache invalidation *)
  let make_snapshot description : Masc.Prompt_preset.snapshot =
    { name = "night-shift"
    ; description
    ; created_at = "2026-12-15T00:00:00Z"
    ; default_revisions = None
    ; prompt_overrides =
        [ { Prompt_override_persistence.key = "keeper.system"
          ; value = "Be concise."
          ; authored_against = "abc123"
          ; template_variables = [ "agent" ]
          }
        ]
    ; instructions = [ ("alpha.toml", "Focus on tests.") ]
    ; assignments = [ ("alpha", "default-runtime") ]
    ; lanes =
        [ { owner = Runtime_schema.Builtin Standalone_lane.Librarian
          ; enabled = true
          ; steps =
              Some
                [ { service = Runtime_service.of_name "claude-code"
                  ; model = "claude-opus-5-6"
                  ; effort = None
                  ; thinking = Some true
                  ; accounts = Some [ "second" ]
                  ; request = []
                  }
                ]
          ; max_output_tokens = Some 2048
          ; names_runtimes = false
          }
        ; { owner = Runtime_schema.Builtin Standalone_lane.Verifier
          ; enabled = false
          ; steps = None
          ; max_output_tokens = None
          ; names_runtimes = false
          }
        ]
    }
  in
  ok_or_fail "save preset v1"
    (Masc.Prompt_preset.save ~base_path (make_snapshot "v1 description"));
  let found_v1 =
    exec_ok ~config ~variables_json:(`Assoc [ ("name", `String "night-shift") ]) query
    |> member "data" |> member "preset"
  in
  Alcotest.(check string) "found preset typename" "PresetDetailFound"
    (found_v1 |> member "__typename" |> to_string);
  let snap_v1 = found_v1 |> member "preset" in
  Alcotest.(check string) "v1 description" "v1 description"
    (snap_v1 |> member "description" |> to_string);
  let lanes = snap_v1 |> member "lanes" |> to_list in
  Alcotest.(check (list string)) "the jobs" [ "librarian_exact"; "verifier_exact" ]
    (List.map (fun lane -> lane |> member "laneId" |> to_string) lanes);
  let own = List.nth lanes 0 in
  let following = List.nth lanes 1 in
  Alcotest.(check (list string)) "the models of a job that lists steps" [ "claude-opus-5-6" ]
    (own |> member "steps" |> to_list
     |> List.map (fun step -> step |> member "model" |> to_string));
  Alcotest.(check int) "its output limit" 2048 (own |> member "maxOutputTokens" |> to_int);
  Alcotest.(check bool) "a job that follows the default order has no steps" true
    (Yojson.Safe.equal (following |> member "steps") `Null);
  (* Overwriting preset invalidates detail cache *)
  ok_or_fail "save preset v2"
    (Masc.Prompt_preset.save ~base_path (make_snapshot "v2 updated"));
  let found_v2 =
    exec_ok ~config ~variables_json:(`Assoc [ ("name", `String "night-shift") ]) query
    |> member "data" |> member "preset"
  in
  Alcotest.(check string) "v2 description after cache invalidation" "v2 updated"
    (found_v2 |> member "preset" |> member "description" |> to_string)

let test_lane_runs_filters_page_and_detail () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  List.iter
    (fun field_name ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name ^ " as CanAdmin")
        true
        (List.exists
           (fun (parent, field, perm) ->
             parent = "Query"
             && field = field_name
             && perm = Graphql_api.Holds Masc_domain.CanAdmin)
           Graphql_api.field_permissions))
    [ "laneRuns"; "laneRunsPage"; "laneRun" ];
  let reg = Masc.Exact_lane_run_registry.global () in
  let base_ts = Unix.gettimeofday () +. 10_000.0 in
  let run_done = "w2d-gql-exact-done" in
  let run_running = "w2d-gql-exact-running" in
  Masc.Exact_lane_run_registry.register_running reg ~run_id:run_done
    ~lane:Masc.Exact_lane_run_registry.Librarian ~actor:"w2d-actor"
    ~started_at:base_ts
    ~input:(Masc.Exact_lane_run_registry.Exact_input (`Assoc [ ("q", `String "first") ]));
  ignore
    (Masc.Exact_lane_run_registry.mark_completed reg ~run_id:run_done
       ~outcome:Masc.Exact_lane_run_registry.Succeeded ~elapsed_s:1.25
       ~selected_slot:(Some "slot-1")
       ~usage:
         { input_tokens = 120
         ; output_tokens = 30
         ; cache_creation_input_tokens = 10
         ; cache_read_input_tokens = 5
         ; cost_usd = Some 0.002
         }
       ~output:(`Assoc [ ("ok", `Bool true) ]) ());
  Masc.Exact_lane_run_registry.register_running reg ~run_id:run_running
    ~lane:Masc.Exact_lane_run_registry.Librarian ~actor:"w2d-actor-2"
    ~started_at:(base_ts +. 100.0)
    ~input:(Masc.Exact_lane_run_registry.Exact_input (`Assoc [ ("q", `String "second") ]));
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let loads = ref [] in
  let together =
    Graphql_api.For_testing.with_memo_load_observer
      (fun label -> loads := label :: !loads)
      (fun () ->
        exec_ok ~config ~caller:admin
          {|{
              laneRuns(limit: 1, runKind: EXACT_OUTPUT) { runId }
              page: laneRunsPage(limit: 1, runKind: EXACT_OUTPUT) {
                runs { runId }
                generatedAt
              }
              other: laneRunsPage(status: RUNNING) { generatedAt }
              detail: laneRun(runId: "w2d-gql-exact-running") {
                ... on LaneRunDetailFound { generatedAt run { runId } }
              }
            }|})
    |> member "data"
  in
  let page = member "page" together in
  Alcotest.(check bool) "list and page select the same rows" true
    (member "laneRuns" together = member "runs" page);
  Alcotest.(check string) "aliases share their observation time"
    (member "generatedAt" page |> to_string)
    (member "other" together |> member "generatedAt" |> to_string);
  let detail = member "detail" together in
  Alcotest.(check string) "detail shares the same observation"
    (member "generatedAt" page |> to_string)
    (member "generatedAt" detail |> to_string);
  List.iter (fun key ->
    Alcotest.(check int) ("one request snapshot for " ^ key) 1
      (List.length (List.filter (String.equal key) !loads)))
    [ "lane_runs"; "verification_runs"; "goal_verification_runs" ];
  (* 1. Filter by status=RUNNING + laneId + runKind *)
  let running_only =
    exec_ok ~config ~caller:admin
      {|{
          laneRuns(laneId: "librarian_exact", runKind: EXACT_OUTPUT, status: RUNNING) {
            runId
            actor
            status
            cursor
            elapsedSeconds
            selectedSlot
            slotObservations { state }
          }
        }|}
    |> member "data" |> member "laneRuns" |> to_list
  in
  Alcotest.(check bool) "running run present" true
    (List.exists (fun r -> r |> member "runId" |> to_string = run_running) running_only);
  Alcotest.(check bool) "completed run excluded by status=RUNNING" false
    (List.exists (fun r -> r |> member "runId" |> to_string = run_done) running_only);
  (* 2. Paged query + cursor progression *)
  let page1 =
    exec_ok ~config ~caller:admin
      {|{
          laneRunsPage(laneId: "librarian_exact", runKind: EXACT_OUTPUT, limit: 1) {
            count
            total
            hasMore
            nextCursor
            generatedAt
            runs { runId cursor }
          }
        }|}
    |> member "data" |> member "laneRunsPage"
  in
  Alcotest.(check int) "page1 count" 1 (page1 |> member "count" |> to_int);
  Alcotest.(check bool) "page1 total >= 2" true (page1 |> member "total" |> to_int >= 2);
  Alcotest.(check bool) "page1 hasMore" true (page1 |> member "hasMore" |> to_bool);
  let next_cursor = page1 |> member "nextCursor" |> to_string in
  let page2 =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("cursor", `String next_cursor) ])
      {|query NextLanePage($cursor: String) {
          laneRunsPage(laneId: "librarian_exact", runKind: EXACT_OUTPUT, limit: 1, cursor: $cursor) {
            runs {
              runId
              actor
              elapsedSeconds
              selectedSlot
              completionOrigin
              usage { inputTokens outputTokens cacheCreationInputTokens cacheReadInputTokens costUsd }
            }
          }
        }|}
    |> member "data" |> member "laneRunsPage" |> member "runs" |> to_list
  in
  Alcotest.(check int) "page2 returns 1 row" 1 (List.length page2);
  let r_done = List.hd page2 in
  Alcotest.(check string) "page2 runId is older completed run" run_done
    (r_done |> member "runId" |> to_string);
  Alcotest.(check string) "page2 completionOrigin" "PRODUCER"
    (r_done |> member "completionOrigin" |> to_string);
  Alcotest.(check string) "page2 selectedSlot" "slot-1"
    (r_done |> member "selectedSlot" |> to_string);
  Alcotest.(check int) "page2 usage inputTokens" 120
    (r_done |> member "usage" |> member "inputTokens" |> to_int);
  (* 3. Single-run detail query: Found and NotFound *)
  let detail_query =
    {|query RunDetail($runId: String!) {
        laneRun(runId: $runId) {
          __typename
          ... on LaneRunDetailFound {
            generatedAt
            inputJson
            outputJson
            inputAvailability { state }
            outputAvailability { state }
            skillEvidenceState
            run { runId actor status selectedSlot }
          }
          ... on LaneRunDetailNotFound { runId }
        }
      }|}
  in
  let found =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("runId", `String run_done) ]) detail_query
    |> member "data" |> member "laneRun"
  in
  Alcotest.(check string) "laneRun found typename" "LaneRunDetailFound"
    (found |> member "__typename" |> to_string);
  Alcotest.(check string) "laneRun inputAvailability" "AVAILABLE"
    (found |> member "inputAvailability" |> member "state" |> to_string);
  Alcotest.(check string) "laneRun outputAvailability" "AVAILABLE"
    (found |> member "outputAvailability" |> member "state" |> to_string);
  Alcotest.(check string) "laneRun skillEvidenceState" "NO_KEEPER_SKILLS"
    (found |> member "skillEvidenceState" |> to_string);
  Alcotest.(check bool) "laneRun outputJson present" true
    (found |> member "outputJson" <> `Null);
  let missing =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("runId", `String "w2d-nonexistent-run") ]) detail_query
    |> member "data" |> member "laneRun"
  in
  Alcotest.(check string) "laneRun missing typename" "LaneRunDetailNotFound"
    (missing |> member "__typename" |> to_string);
  Alcotest.(check string) "laneRun missing runId" "w2d-nonexistent-run"
    (missing |> member "runId" |> to_string);
  (* Complete the exact run after its list is captured but before detail hydration. *)
  let completed = ref false in
  let complete_after_list label =
    if String.equal label "verification_runs" && not !completed then (
      completed := true;
      match Masc.Exact_lane_run_registry.mark_completed reg ~run_id:run_running
              ~outcome:Masc.Exact_lane_run_registry.Succeeded ~elapsed_s:1.
              ~selected_slot:(Some "slot-1") ~output:(`String "finished") () with
      | Ok () -> ()
      | Error _ -> Alcotest.fail "fixture could not complete the selected run")
  in
  let observed =
    Graphql_api.For_testing.with_memo_load_observer complete_after_list (fun () ->
      exec_ok ~config ~caller:admin
        {|{
            laneRunsPage(status: RUNNING, runKind: EXACT_OUTPUT, limit: 1) {
              runs { runId status }
            }
            laneRun(runId: "w2d-gql-exact-running") {
              ... on LaneRunDetailFound {
                run { runId status }
                inputAvailability { error { code } }
                outputJson
              }
            }
          }|})
    |> member "data"
  in
  let detail = member "laneRun" observed in
  Alcotest.(check bool) "a completion does not split one observation" true
    (member "run" detail = (member "laneRunsPage" observed |> member "runs" |> to_list |> List.hd));
  Alcotest.(check string) "the result has moved since selection" "SNAPSHOT_CHANGED"
    (member "inputAvailability" detail |> member "error" |> member "code" |> to_string);
  Alcotest.(check bool) "no late result on the running row" true
    (member "outputJson" detail = `Null);
  let fresh =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("runId", `String run_running) ]) detail_query
    |> member "data" |> member "laneRun"
  in
  Alcotest.(check string) "a new request sees the completion" "SUCCEEDED"
    (member "run" fresh |> member "status" |> to_string)

let test_wiki_index_and_lint_share_wiki_lint_type () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let json =
    exec_ok ~config
      {|{
        wikiIndex { lint { __typename totalFindings orphans } }
        wikiLint { __typename totalFindings orphans }
        oldIndexLintType: __type(name: "WikiIndexLint") { name }
      }|}
  in
  let open Yojson.Safe.Util in
  let data = json |> member "data" in
  let index_lint = data |> member "wikiIndex" |> member "lint" in
  let lint = data |> member "wikiLint" in
  Alcotest.(check string) "index uses the shared WikiLint object" "WikiLint"
    (index_lint |> member "__typename" |> to_string);
  Alcotest.(check string) "the root lint uses the same object" "WikiLint"
    (lint |> member "__typename" |> to_string);
  Alcotest.(check int) "both reads count the same findings" 0
    (index_lint |> member "totalFindings" |> to_int);
  Alcotest.(check int) "root total" 0 (lint |> member "totalFindings" |> to_int);
  Alcotest.(check (list string)) "index orphans" []
    (index_lint |> member "orphans" |> to_list |> List.map to_string);
  Alcotest.(check (list string)) "root orphans" []
    (lint |> member "orphans" |> to_list |> List.map to_string);
  Alcotest.(check bool) "the duplicate index lint object is gone" true
    (data |> member "oldIndexLintType" = `Null)

let put_wiki_page ~config ~now ~slug ~title ~source ~tags ~body () =
  let body_str =
    Yojson.Safe.to_string
      (`Assoc
        [ "title", `String title
        ; "summary", `String (title ^ " summary")
        ; "source", `String source
        ; "tags", `List (List.map (fun tag -> `String tag) tags)
        ; "body", `String body
        ])
  in
  match
    Server_dashboard_http_wiki.put_page_json ~now ~config ~actor:"tester"
      ~slug ~body_str ()
  with
  | Ok _ -> ()
  | Error (_, json) ->
      Alcotest.fail ("wiki fixture PUT failed: " ^ Yojson.Safe.to_string json)

let create_wiki_connection_fixture ~base_path ~config =
  let alpha_body = "needle-alpha\n[Beta](beta.md)\n[Gamma](gamma.md)" in
  put_wiki_page ~config ~now:1_700_000_000. ~slug:"alpha" ~title:"Alpha"
    ~source:"research" ~tags:[ "shared" ] ~body:alpha_body ();
  put_wiki_page ~config ~now:1_700_086_400. ~slug:"beta" ~title:"Beta"
    ~source:"observation" ~tags:[ "Ops" ]
    ~body:"needle-beta\n[Gamma](gamma.md)" ();
  put_wiki_page ~config ~now:1_700_172_800. ~slug:"gamma" ~title:"Gamma"
    ~source:"research" ~tags:[ "shared" ] ~body:"needle-gamma" ();
  let gamma_path =
    match Masc.Wiki_pages.load ~base_path with
    | Error msg -> Alcotest.fail ("wiki fixture path read failed: " ^ msg)
    | Ok loaded ->
      (match
         List.find_map
           (function
             | Masc.Wiki_pages.Loaded_readable page when String.equal page.slug "gamma" ->
                 Some page.file
             | Masc.Wiki_pages.Loaded_readable _ | Masc.Wiki_pages.Loaded_unreadable _ -> None)
           loaded
       with
       | Some path -> path
       | None -> Alcotest.fail "wiki fixture gamma is missing")
  in
  alpha_body, gamma_path

let wiki_connection_slugs pages =
  let open Yojson.Safe.Util in
  pages |> member "edges" |> to_list
  |> List.map (fun edge -> edge |> member "node" |> member "slug" |> to_string)

let test_wiki_page_connection_keyset_filters_and_facets () =
  with_workspace @@ fun ~base_path ~config ->
  ignore (create_wiki_connection_fixture ~base_path ~config);
  let open Yojson.Safe.Util in
  let index =
    exec_ok ~config
      {|{
        wikiIndex {
          pagesTotal
          pages(first: 2, sort: UPDATED) {
            totalCount
            edges { cursor node { slug } }
            pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
          }
          tags { tag count }
          sources { source count }
        }
      }|}
    |> member "data" |> member "wikiIndex"
  in
  let first = index |> member "pages" in
  Alcotest.(check int) "every readable page" 3 (index |> member "pagesTotal" |> to_int);
  Alcotest.(check int) "unfiltered connection total" 3 (first |> member "totalCount" |> to_int);
  Alcotest.(check (list string)) "newest two first" [ "gamma"; "beta" ]
    (wiki_connection_slugs first);
  Alcotest.(check bool) "another page exists" true
    (first |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  let beta_cursor =
    first |> member "edges" |> to_list |> List.tl |> List.hd |> member "cursor" |> to_string
  in
  let after =
    exec_ok ~config
      ~variables_json:(`Assoc [ "cursor", `String beta_cursor ])
      {|query WikiAfter($cursor: String) {
          wikiIndex { pages(first: 2, after: $cursor, sort: UPDATED) {
            edges { node { slug } }
            pageInfo { hasNextPage hasPreviousPage }
          } }
        }|}
    |> member "data" |> member "wikiIndex" |> member "pages"
  in
  Alcotest.(check (list string)) "after continues without duplication" [ "alpha" ]
    (wiki_connection_slugs after);
  Alcotest.(check bool) "the older page has no successor" false
    (after |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  Alcotest.(check bool) "the older page has a predecessor" true
    (after |> member "pageInfo" |> member "hasPreviousPage" |> to_bool);
  let backward =
    exec_ok ~config
      ~variables_json:(`Assoc [ "cursor", `String beta_cursor ])
      {|query WikiBefore($cursor: String) {
          wikiIndex { pages(last: 1, before: $cursor, sort: UPDATED) {
            edges { node { slug } }
          } }
        }|}
    |> member "data" |> member "wikiIndex" |> member "pages"
  in
  Alcotest.(check (list string)) "before selects the preceding window" [ "gamma" ]
    (wiki_connection_slugs backward);
  let slugs_for query =
    exec_ok ~config query
    |> member "data" |> member "wikiIndex" |> member "pages"
    |> wiki_connection_slugs
  in
  Alcotest.(check (list string)) "title order" [ "alpha"; "beta"; "gamma" ]
    (slugs_for {|{ wikiIndex { pages(first: 3, sort: TITLE) { edges { node { slug } } } } }|});
  Alcotest.(check (list string)) "rank order with slug ties" [ "gamma"; "beta"; "alpha" ]
    (slugs_for {|{ wikiIndex { pages(first: 3, sort: RANK) { edges { node { slug } } } } }|});
  Alcotest.(check (list string)) "tag is case insensitive" [ "beta" ]
    (slugs_for {|{ wikiIndex { pages(first: 3, tag: "OPS") { edges { node { slug } } } } }|});
  Alcotest.(check (list string)) "source is exact" [ "beta" ]
    (slugs_for {|{ wikiIndex { pages(first: 3, source: OBSERVATION) { edges { node { slug } } } } }|});
  Alcotest.(check (list (pair string int))) "facets span the unfiltered wiki"
    [ "Ops", 1; "shared", 2 ]
    (index |> member "tags" |> to_list
     |> List.map (fun row -> row |> member "tag" |> to_string, row |> member "count" |> to_int)
     |> List.sort compare);
  Alcotest.(check (list (pair string int))) "source facets span the unfiltered wiki"
    [ "DIRECT_EXPERIENCE", 0; "RESEARCH", 2; "EXPERIMENT", 0; "OBSERVATION", 1 ]
    (index |> member "sources" |> to_list
     |> List.map (fun row -> row |> member "source" |> to_string, row |> member "count" |> to_int));
  let invalid =
    exec_ok ~config
      {|{ wikiIndex { pages(first: 1, after: "not-a-cursor") { edges { node { slug } } } } }|}
  in
  Alcotest.(check bool) "a malformed cursor is refused" true
    (invalid |> member "errors" |> to_list |> List.length > 0)

let test_wiki_page_connection_evicted_cursor_anchor () =
  with_workspace @@ fun ~base_path ~config ->
  let _, gamma_path = create_wiki_connection_fixture ~base_path ~config in
  let open Yojson.Safe.Util in
  let first =
    exec_ok ~config
      {|{ wikiIndex { pages(first: 1, sort: UPDATED) {
            edges { cursor node { slug } }
          } } }|}
    |> member "data" |> member "wikiIndex" |> member "pages"
  in
  let gamma_cursor =
    first |> member "edges" |> to_list |> List.hd |> member "cursor" |> to_string
  in
  Unix.unlink (Filename.concat (Masc.Tool_wiki.wiki_root ~base_path) gamma_path);
  let after =
    exec_ok ~config
      ~variables_json:(`Assoc [ "cursor", `String gamma_cursor ])
      {|query WikiEvictedAfter($cursor: String) {
          wikiIndex { pages(first: 2, after: $cursor, sort: UPDATED) {
            edges { node { slug } }
          } }
        }|}
    |> member "data" |> member "wikiIndex" |> member "pages"
  in
  Alcotest.(check (list string)) "keyset survives anchor eviction" [ "beta"; "alpha" ]
    (wiki_connection_slugs after)

let test_wiki_page_node_batch_search_and_detail () =
  with_workspace @@ fun ~base_path ~config ->
  let alpha_body, _ = create_wiki_connection_fixture ~base_path ~config in
  let open Yojson.Safe.Util in
  let direct =
    exec_ok ~config
      {|{ wikiPage(slug: "alpha") {
            id slug title
            detail {
              bodyMarkdown
              outgoingLinks { kind target }
              backlinks
              lintFindings { subject }
            }
          } }|}
    |> member "data" |> member "wikiPage"
  in
  let alpha_id = direct |> member "id" |> to_string in
  Alcotest.(check string) "detail keeps the body" (alpha_body ^ "\n")
    (direct |> member "detail" |> member "bodyMarkdown" |> to_string);
  Alcotest.(check (list string)) "detail resolves outgoing pages" [ "beta"; "gamma" ]
    (direct |> member "detail" |> member "outgoingLinks" |> to_list
     |> List.map (fun link -> link |> member "target" |> to_string));
  let refetched =
    exec_ok ~config
      ~variables_json:(`Assoc [ "id", `String alpha_id ])
      {|query WikiNode($id: ID!) {
          node(id: $id) {
            __typename
            ... on WikiPage { id slug detail { bodyMarkdown } }
          }
        }|}
    |> member "data" |> member "node"
  in
  Alcotest.(check string) "Node typename" "WikiPage" (refetched |> member "__typename" |> to_string);
  Alcotest.(check string) "Node keeps the canonical id" alpha_id (refetched |> member "id" |> to_string);
  Alcotest.(check string) "Node resolves detail" (alpha_body ^ "\n")
    (refetched |> member "detail" |> member "bodyMarkdown" |> to_string);
  let batch =
    exec_ok ~config
      {|{ wikiPages(slugs: ["beta", "missing", "alpha"]) { id slug title } }|}
    |> member "data" |> member "wikiPages" |> to_list
  in
  Alcotest.(check (list (option string))) "batch preserves order and absence"
    [ Some "beta"; None; Some "alpha" ]
    (List.map (fun page ->
       if page = `Null then None else Some (page |> member "slug" |> to_string)) batch);
  Alcotest.(check string) "batch and detail normalize to one id" alpha_id
    (List.nth batch 2 |> member "id" |> to_string);
  let search =
    exec_ok ~config
      {|{ wikiSearch(query: "needle-alpha") {
            results { page { id slug title } score matchTier snippets { line text } }
          } }|}
    |> member "data" |> member "wikiSearch" |> member "results" |> to_list
  in
  Alcotest.(check int) "one canonical search hit" 1 (List.length search);
  let hit = List.hd search in
  Alcotest.(check string) "search references the same page" alpha_id
    (hit |> member "page" |> member "id" |> to_string);
  Alcotest.(check string) "search keeps its match tier" "WHOLE_QUERY"
    (hit |> member "matchTier" |> to_string);
  let malformed =
    exec_ok ~config {|{ node(id: "not-a-global-id") { id } }|}
    |> member "data" |> member "node"
  in
  Alcotest.(check bool) "malformed Node ids are absent" true (malformed = `Null);
  let old_summary =
    exec_ok ~config {|{ __type(name: "WikiPageSummary") { name } }|}
    |> member "data" |> member "__type"
  in
  Alcotest.(check bool) "the duplicate summary type is gone" true (old_summary = `Null)

let test_wiki_save_mutation () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let operation =
    {|mutation Save($input: SaveWikiPageInput!) {
        saveWikiPage(input: $input) {
          __typename
          ... on SaveWikiPageSuccess {
            action slug revision sha256 warnings missingMediaRefs
            savedPage: page { id slug revision detail { bodyMarkdown } }
          }
          ... on SaveWikiPageConflict {
            message
            currentPage: page { id slug revision detail { bodyMarkdown } }
          }
          ... on SaveWikiPageValidationFailure { field message }
          ... on SaveWikiPageUnavailable { message }
        }
      }|}
  in
  let input ?expected_revision ?expected_sha256 ?(source = "RESEARCH") ?(body = "second") slug =
    `Assoc
      ([ "slug", `String slug
       ; "title", `String (slug ^ " title")
       ; "summary", `String (slug ^ " summary")
       ; "source", `String source
       ; "tags", `List [ `String "ops" ]
       ; "body", `String body
       ; "note", `String "mutation test"
       ]
       @ (match expected_revision with
          | None -> []
          | Some revision -> [ "expectedRevision", `Int revision ])
       @ (match expected_sha256 with
          | None -> []
          | Some sha -> [ "expectedSha256", `String sha ]))
  in
  let save ?(caller = Masc_test_deps.operator_caller ()) value =
    exec_ok ~config ~caller ~variables_json:(`Assoc [ "input", value ]) operation
    |> member "data" |> member "saveWikiPage"
  in
  let created = save (input ~body:"first" "relay-save") in
  Alcotest.(check string) "create returns success" "SaveWikiPageSuccess"
    (created |> member "__typename" |> to_string);
  Alcotest.(check string) "create action" "CREATED" (created |> member "action" |> to_string);
  Alcotest.(check int) "create revision" 1 (created |> member "revision" |> to_int);
  Alcotest.(check string) "create returns canonical detail" "first\n"
    (created |> member "savedPage" |> member "detail" |> member "bodyMarkdown" |> to_string);
  let created_sha = created |> member "sha256" |> to_string in
  let without_cas = save (input "relay-save") in
  Alcotest.(check string) "update without CAS conflicts" "SaveWikiPageConflict"
    (without_cas |> member "__typename" |> to_string);
  Alcotest.(check int) "conflict includes current page" 1
    (without_cas |> member "currentPage" |> member "revision" |> to_int);
  Alcotest.(check string) "conflict includes current body" "first\n"
    (without_cas |> member "currentPage" |> member "detail" |> member "bodyMarkdown" |> to_string);
  let stale = save (input ~expected_revision:0 ~expected_sha256:"stale" "relay-save") in
  Alcotest.(check string) "stale CAS conflicts" "SaveWikiPageConflict"
    (stale |> member "__typename" |> to_string);
  let updated = save (input ~expected_revision:1 ~expected_sha256:created_sha "relay-save") in
  Alcotest.(check string) "valid update succeeds" "SaveWikiPageSuccess"
    (updated |> member "__typename" |> to_string);
  Alcotest.(check string) "update action" "UPDATED" (updated |> member "action" |> to_string);
  Alcotest.(check int) "update revision" 2 (updated |> member "revision" |> to_int);
  Alcotest.(check string) "update returns new body" "second\n"
    (updated |> member "savedPage" |> member "detail" |> member "bodyMarkdown" |> to_string);
  let updated_sha = updated |> member "sha256" |> to_string in
  let changed_source =
    save (input ~source:"OBSERVATION" ~expected_revision:2 ~expected_sha256:updated_sha "relay-save")
  in
  Alcotest.(check string) "source change is validation failure" "SaveWikiPageValidationFailure"
    (changed_source |> member "__typename" |> to_string);
  Alcotest.(check string) "source field" "source" (changed_source |> member "field" |> to_string);
  let invalid_body = save (input ~body:"" ~expected_revision:2 ~expected_sha256:updated_sha "relay-save") in
  Alcotest.(check string) "empty body is validation failure" "SaveWikiPageValidationFailure"
    (invalid_body |> member "__typename" |> to_string);
  Alcotest.(check string) "body field" "body" (invalid_body |> member "field" |> to_string);
  let unexpected_create_cas = save (input ~expected_revision:1 "other") in
  Alcotest.(check string) "create with CAS conflicts" "SaveWikiPageConflict"
    (unexpected_create_cas |> member "__typename" |> to_string);
  Alcotest.(check bool) "create conflict has no current page" true
    (unexpected_create_cas |> member "currentPage" = `Null);
  let player =
    { (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.role = Masc_domain.Player }
  in
  let denied =
    exec_ok ~config ~caller:player
      ~variables_json:(`Assoc [ "input", input "denied" ]) operation
  in
  Alcotest.(check bool) "player receives FORBIDDEN" true
    (denied |> member "errors" |> to_list |> List.exists (fun error ->
       error |> member "extensions" |> member "code" |> to_string = "FORBIDDEN"));
  let get_refusal =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~variables_json:(`Assoc [ "input", input "get-refusal" ])
      ~query:operation ()
  in
  Alcotest.(check bool) "GET refuses mutation" true (get_refusal.status = `Bad_request);
  let root = Masc.Tool_wiki.wiki_root ~base_path in
  Unix.rename root (root ^ ".bak");
  let descriptor = Unix.openfile root [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600 in
  Unix.close descriptor;
  let unavailable = save (input "unavailable") in
  Alcotest.(check string) "storage failure is typed" "SaveWikiPageUnavailable"
    (unavailable |> member "__typename" |> to_string)

let () =
  let open Alcotest in
  run "Graphql_api"
    [ ( "schema"
      , [ test_case "sdl matches schema.graphql" `Quick
            test_sdl_matches_schema_file
        ; test_case "wiki index and lint share WikiLint" `Quick
            test_wiki_index_and_lint_share_wiki_lint_type
        ; test_case "all enum values are exhaustive uppercase" `Quick
            test_enum_exhaustiveness
        ; test_case "Rocq verification is lazy and request-scoped" `Quick test_rocq_projection
        ] )
    ; ( "wiki"
      , [ test_case "Connection keyset filters facets and malformed cursors" `Quick
            test_wiki_page_connection_keyset_filters_and_facets
        ; test_case "Connection cursor survives anchor eviction" `Quick
            test_wiki_page_connection_evicted_cursor_anchor
        ; test_case "canonical Node batch search and nested detail" `Quick
            test_wiki_page_node_batch_search_and_detail
        ; test_case "CAS save mutation, validation, authorization and storage outcomes" `Quick
            test_wiki_save_mutation
        ] )
    ; ( "planning"
      , [ test_case "snapshot measures, paused resumePhase, cache, node round-trip"
            `Quick test_planning_snapshot_and_node_roundtrip
        ; test_case "corrupt goals.json returns GoalStoreUnavailable" `Quick
            test_goal_store_unavailable_union
        ] )
    ; ( "goals"
      , [ test_case "snapshot linked tasks, summary, and lazy activity" `Quick
            test_goals_snapshot_and_linked_tasks
        ; test_case "a Goal names the Keepers that hold its tasks" `Quick
            test_goal_names_the_keepers_that_hold_its_tasks
        ; test_case "corrupt task links returns GoalTaskLinksUnavailable with core goals"
            `Quick test_goals_task_links_unavailable_preserves_goals
        ; test_case "corrupt goals.json returns GoalStoreUnavailable on Query.goals"
            `Quick test_goals_store_unavailable
        ] )
    ; ( "goalMeasurement"
      , [ test_case "each evidence reference form reads as its own union member"
            `Quick test_goal_measurement_evidence_forms
        ; test_case "a measurement of an earlier criterion reads as not recorded"
            `Quick test_goal_measurement_of_an_earlier_criterion_is_not_recorded
        ; test_case "an unreadable store, also one with unresolvable evidence, reads as unavailable"
            `Quick test_goal_measurement_unreadable_store
        ] )
    ; ( "keeperGroups"
      , [ test_case "grouping, trimming, null-last ordering, unreadable retention, delete visibility"
            `Quick test_keeper_groups_snapshot_semantics
        ; test_case "Keeper_types_profile.group_keepers SSOT and Cache_stats_types states"
            `Quick test_keeper_groups_ssot_and_cache_ready_states
        ] )
    ; ( "verificationRuns"
      , [ test_case "running/completed runs and tool/stage enum serialization"
            `Quick test_verification_runs_query
        ; test_case "goal review runs, evaluated verdict enums, and scan_skipped"
            `Quick test_goal_verification_runs_query
        ] )
    ; ( "runtimeObservables"
      , [ test_case "served metric coverage, decimal byte strings, store enums, and player RBAC"
            `Quick test_runtime_observables_query_and_coverage
        ] )
    ; ( "runtime"
      , [ test_case "mcpClients sorting, timestamp provenance, node round-trip"
            `Quick test_mcp_clients_and_node_roundtrip
        ; test_case "cacheStats union branches, fail-closed reader, live parity"
            `Quick test_cache_stats_union_and_fail_closed
        ] )
    ; ( "player"
      , [ test_case "is refused the reads of the workspace"
            `Quick test_player_is_refused_workspace_reads
        ] )
    ; ( "runtimeResolved"
      , [ test_case "renders the loaded runtimes and lanes typed"
            `Quick test_runtime_resolved_query
        ; test_case "the binding marked is-default is the default"
            `Quick test_runtime_resolved_is_default
        ; test_case "raw declarations match the active catalogue before editing"
            `Quick test_runtime_raw_matches_loaded_config
        ; test_case "model tables and editable binding tables have separate identities"
            `Quick test_runtime_binding_tables
        ; test_case "review model identity, labels, effort eligibility and readiness come from server catalog SSOT"
            `Quick test_runtime_resolved_review_model_catalog
        ] )
    ; ( "worldMemory"
      , [ test_case "renders indexCount, log union, digest counts, claim facets/seq/scrubbed proposals, and edge createdSeq"
            `Quick test_world_memory_query
        ; test_case "an unreadable database is an error, not an empty memory"
            `Quick test_an_unreadable_world_memory_is_an_error
        ] )
    ; ( "runtimeAccounts"
      , [ test_case "lists the accounts typed, with their windows or since when they have been silent"
            `Quick test_runtime_accounts_query
        ] )
    ; ( "keeperCosts"
      , [ test_case "hands the reader's window over typed, fails closed without a reader and carries its refusal"
            `Quick test_keeper_costs_query
        ] )
    ; ( "keeperGatewaySpend"
      , [ test_case "answers an empty ledger as an empty window and refuses a window outside the kept days"
            `Quick test_keeper_gateway_spend_query
        ; test_case "puts a request's label, counts and allowance on the fields of its row"
            `Quick test_keeper_gateway_spend_rows_reach_their_fields
        ] )
    ; ( "runtimeProbe"
      , [ test_case "hands the loop's probe over typed, passes force through and fails closed without a reader"
            `Quick test_runtime_probe_query
        ] )
    ; ( "toolSeries"
      , [ test_case "hands the chart's buckets, totals and top tools over typed, passes width, span, offset and tool through and fails closed without a reader"
            `Quick test_tool_series_query
        ] )
    ; ( "runtimeMetrics"
      , [ test_case "exposes bucketMinutes, attributedReadings and per-runtime readingCount"
            `Quick test_runtime_metrics_query
        ] )
    ; ( "modelsMetrics"
      , [ test_case "hands the Models view's rows over typed under their lane labels, passes the window and bucket through and fails closed without a reader"
            `Quick test_models_metrics_query
        ] )
    ; ( "setupInventory"
      , [ test_case "names the runtimes of an account and looks up its login"
            `Quick test_setup_inventory_names_the_runtimes_of_an_account
        ] )
    ; ( "personIntegrations"
      , [ test_case "answers a member and refuses a Player and a service"
            `Quick test_person_integrations_query
        ] )
    ; ( "personalKeepers"
      , [ test_case "maps the Keepers a person owns"
            `Quick test_personal_keepers_view_maps_owned
        ; test_case "answers a person, and refuses a Player, a service and a missing state"
            `Quick test_personal_keepers_query
        ] )
    ; ( "providerAccounts"
      , [ test_case "refuses a Player, a service, a missing state and an unknown person"
            `Quick test_provider_accounts_query
        ] )
    ; ( "skills"
      , [ test_case "answers with a catalog member" `Quick test_skills_query
        ; test_case "a rejected Skill says why" `Quick
            test_a_rejected_skill_says_why
        ] )
    ; ( "keeperLateApprovalAttempts"
      , [ test_case "Admin lists the attempts and a Player is refused"
            `Quick test_keeper_late_approval_attempts_query
        ] )
    ; ( "keeperPrivateReads"
      , [ test_case "four Keeper record reads declare CanReadState and are judged per Keeper"
            `Quick test_keeper_private_reads_declare_read_state_and_judge_the_keeper
        ; test_case "Worker reads four record views for an admitted Keeper"
            `Quick test_worker_reads_admitted_keeper_records
        ; test_case "failed turns carry causes and count what they leave out"
            `Quick test_keeper_failed_turns_reads_causes_from_decision_logs
        ] )
    ; ( "taskLoop"
      , [ test_case "enum variable WEEK/DAY/MONTH, snapshot metrics, and unreadable union"
            `Quick test_task_loop_query_and_enum_variable
        ] )
    ; ( "harnessHealth"
      , [ test_case "idle/healthy overview, calibration math, closed decision/reason, date window"
            `Quick test_harness_health_query
        ; test_case "model identity pairs compare recorded responses, not runtime names"
            `Quick test_harness_health_model_identity_pairs
        ; test_case "strict YYYY-MM-DD validation, one-sided bounds, TTL cache, observer invalidation"
            `Quick test_harness_health_validation_and_cache
        ; test_case "bounded 64-entry cache deterministically evicts oldest entry"
            `Quick test_harness_health_cache_bounded_eviction
        ] )
    ; ( "gateToolEvents"
      , [ test_case "window default and clamp, readable queue member" `Quick
            test_gate_tool_events_query
        ] )
    ; ( "connectorsLanesPreset"
      , [ test_case "GateConnector parity fields and gateConnectorNames cursor pagination"
            `Quick test_gate_connectors_parity_and_names_cursor_pagination
        ; test_case "Query.preset detail union (Found/NotFound/Unavailable) and cache invalidation"
            `Quick test_preset_detail_query_union_and_cache
        ; test_case "Query.laneRuns filters, laneRunsPage cursor pagination, and laneRun detail"
            `Quick test_lane_runs_filters_page_and_detail
        ] )
    ; ( "auth"
      , [ test_case "permission set narrowing denies planning, goals, keeperGroups, and node"
            `Quick test_permission_set_narrowing_denies_reads
        ; test_case "player denied and worker allowed on Query.goals" `Quick
            test_goals_player_denied_worker_allowed
        ; test_case "player denied and worker allowed on Query.keeperGroups" `Quick
            test_keeper_groups_player_denied_worker_allowed
        ; test_case "permission denials carry extensions.code=FORBIDDEN while other failures omit extensions" `Quick
            test_forbidden_extensions_code_and_non_permission_failures
        ] )
    ; ( "verificationSummary"
      , [ test_case "counts the request store, refuses a Player"
            `Quick test_verification_summary_query
        ; test_case "verificationRequests filters by taskId with trim and blank fallback"
            `Quick test_verification_requests_task_id_filter
        ; test_case "verificationRequests exposes total across pages and requiredArtifactsError"
            `Quick test_verification_requests_total_and_required_artifacts_error
        ] )
    ; ( "repositories"
      , [ test_case "exposes syncInterval, updatedAt, aliases and RepositoryPulls.keepers union"
            `Quick test_repositories_and_repository_pulls_fields
        ; test_case "repositoryPulls rows join Keepers and reviews" `Quick
            test_repository_pulls_rows
        ] )
    ; ( "tasks"
      , [ test_case "all 6 TaskLifecycle variants, goalId, contract, and TasksBacklogUnavailable"
            `Quick test_tasks_query_all_lifecycles_and_unavailable
        ; test_case "a Task's flaw rejections read as stored"
            `Quick test_task_flaw_rejections_read_as_stored
        ; test_case "tasksConnection keyset pagination (prepend, eviction, bad cursor)"
            `Quick test_tasks_connection_keyset_prepend_eviction_and_bad_cursor
        ; test_case "Query.node resolves Task, VerificationRun, KeeperGroup (incl. ungrouped) and enforces auth"
            `Quick test_node_resolves_task_verification_run_keeper_group_and_auth
        ; test_case "Query.node answers each caller the way the id's root field does"
            `Quick test_node_answers_like_its_root
        ; test_case "Query.node fails where its root answers Unavailable"
            `Quick test_node_fails_where_its_root_is_unavailable
        ; test_case "Query.node is the only Any_caller field"
            `Quick test_only_node_lets_any_caller_in
        ] )
    ; ( "entityGraph"
      , [ test_case "cross-entity edges (Goal<->Task<->VerificationRun, GoalVerificationReviewRun->Goal, McpClient->KeeperGroup) and per-request memoization"
            `Quick test_cross_entity_edges_and_per_request_memoization
        ; test_case "per-request entity edge budget caps cyclic Goal.tasks and Goal.tasksConnection expansion"
            `Quick test_entity_edge_resolution_budget_caps_cyclic_expansion
        ] )
    ; ( "validation"
      , [ test_case "unknown fields, depth ceiling, mutation gate, bad variables"
            `Quick test_pre_execution_validation_and_mutation_gate
        ; test_case "Relay fragment spread, inline fragments, variables, directives"
            `Quick test_relay_shaped_query
        ; test_case "HTTP envelope flags, validated-doc cache mutation gate, workspace memory cache invalidation"
            `Quick test_http_envelope_validated_doc_cache_and_workspace_memory_invalidation
        ; test_case "generation-stamped response cache fast path, caller authz, invalidation, and impure/error exclusions"
            `Quick test_response_cache_fastpath_authz_invalidation_and_exclusions
        ] )
    ; ( "patchbay"
      , [ test_case "Query.patchbay snapshot, unresolved statuses, tools"
            `Quick test_patchbay_query
        ; test_case "a passage line names the channel of the post that called the owner"
            `Quick test_patchbay_passage_names_the_channel
        ; test_case "patchbay reads a replaced tool at the same registry size"
            `Quick test_patchbay_same_count_replacement
        ; test_case "patchbay goalProducerHold shows why the Goal producer stopped"
            `Quick test_patchbay_goal_producer_hold
        ; test_case "savePatch and deletePatch validation and 2-tier authority"
            `Quick test_patchbay_save_and_delete_patch_authority
        ; test_case "savePatch names the walk laws an enabled patch breaks"
            `Quick test_patchbay_save_names_the_walk_laws_it_refuses
      ; Alcotest.test_case "Fusion preset template survives a directed edit and GraphQL save"
            `Quick test_patchbay_fusion_template_edit_and_save
        ; test_case "a patchbay mutation announces only what it stores"
            `Quick test_patchbay_mutations_announce_only_what_they_store
        ; test_case "patch creation, replacement, repair and deletion respect the version read"
            `Quick test_patchbay_save_create_only
        ; test_case
            "savePatch and deletePatch storage failure is PatchStorageFailure \
             without host paths"
            `Quick
            test_patchbay_save_patch_io_failure_is_not_validation_and_hides_host_paths
        ; test_case
            "a Keeper's refusal over an unparsable stored patch quotes no \
             stored value"
            `Quick
            test_patchbay_keeper_refusal_over_unparsable_patch_quotes_no_stored_value
        ; test_case "Query.patchbay availableAddons visibility"
            `Quick test_patchbay_available_addons_visibility
        ; test_case
            "Query.patchbay produced counts utility outputs and installed add-ons"
            `Quick test_patchbay_produced_counts_utility_outputs_and_installed_addons
        ; test_case
            "Query.patchbay refusedAddons names an unreadable declaration load"
            `Quick test_patchbay_refused_addons_name_an_unreadable_declaration_load
        ; test_case "Query.patchbay availableAddons carry the package description"
            `Quick test_patchbay_available_addons_carry_package_description
        ; test_case "cross-patch turnless cycle refusal and offline quarantine"
            `Quick test_patchbay_cross_patch_cycle_enforcement
        ; test_case "saveKeeperGroup and deleteKeeperGroup CanAdmin and GroupHasMembers"
            `Quick test_patchbay_keeper_group_mutations
        ; test_case "uploadCheckHarness, cancelCheckRun and a group's checkRuns"
            `Quick test_check_harness_and_cancel_mutations
        ; test_case "saveKeeperGroup refuses a goal id the Goal store does not hold"
            `Quick test_patchbay_save_keeper_group_refuses_unknown_goal
        ; test_case "saveKeeperGroup stores, refuses, keeps and clears requires"
            `Quick test_patchbay_save_keeper_group_requires_identities
        ; test_case "saveKeeperGroup stores, refuses, keeps and clears checks"
            `Quick test_patchbay_save_keeper_group_checks
        ; test_case "shutGuestPaths tells whoever may change the guests"
            `Quick test_patchbay_shut_guest_paths
        ; test_case "patchbay field_permissions, RBAC narrowing, GET mutation rejection"
            `Quick test_patchbay_rbac_and_get_mutation_rejection
        ; test_case "configuredKeeperNames, setKeeperGroup"
            `Quick test_patchbay_configured_keepers_and_set_keeper_group
        ; test_case "a person's definition is not opened"
            `Quick test_a_persons_definition_is_not_opened
        ; test_case "setKeeperGroup and deleteKeeperGroup wait for group and Keeper locks"
            `Quick test_patchbay_group_membership_waits_for_locks
        ; test_case "deleteKeeperGroup refuses while a config journal awaits recovery"
            `Quick test_delete_keeper_group_waits_for_config_recovery
        ; test_case "patch archetype/cover round-trip, validation, and lock-safe delete"
            `Quick test_patchbay_archetype_and_cover_roundtrip
        ; test_case "patch mounted, pinned bays and stage layout"
            `Quick test_patchbay_mounted_bays_and_layout
        ; test_case "patchbayDock: drop, questions, targets, refusal, one-of inputs, RBAC"
            `Quick test_patchbay_dock
        ; test_case "patchbayDraft draws an unsaved document as a patch"
            `Quick test_patchbay_draft
        ; test_case "patchbayReseat puts a module in a seat an unsaved document names"
            `Quick test_patchbay_reseat
        ; test_case "aiCoverAvailable and generateLaneCover RBAC, validation, stubbed gen, quota fallback"
            `Quick test_patchbay_ai_cover_generation
        ; test_case "PatchbayOutJack produced flags and cable fromJackProduced"
            `Quick test_patchbay_out_jacks_produced
        ; test_case "cable ends and offered out jacks carry the grammar's parse"
            `Quick test_patchbay_jack_parts
        ] )
    ]
