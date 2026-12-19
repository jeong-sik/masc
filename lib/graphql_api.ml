module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)
module StringSet = Set.Make (String)

type response_status = [ `OK | `Bad_request ]

type response = {
  status : response_status;
  body : string;
}

type preencoded_response = {
  body : string;
  etag : string;
  digest : Digest.t;
}

type http_payload =
  | Response_json of Yojson.Basic.t
  | Response_error_body of string
  | Response_preencoded of preencoded_response

type http_response = {
  http_status : response_status;
  http_payload : http_payload;
  has_data : bool;
  has_errors : bool;
}

type cache_ready_state = Cache_stats_types.cache_ready_state =
  | Cache_fresh
  | Cache_stale
  | Cache_expired

type cache_entry_stat = Cache_stats_types.cache_entry_stat =
  | Cache_ready_entry of {
      key : string;
      state : cache_ready_state;
      ttl_remaining_ms : int;
      stale_remaining_ms : int;
    }
  | Cache_computing_entry of {
      key : string;
      computing_for_ms : int;
      has_stale_fallback : bool;
    }

type cache_stats_snapshot = Cache_stats_types.cache_stats_snapshot = {
  entries : int;
  fresh : int;
  stale : int;
  expired : int;
  computing : int;
  max_entries : int;
  hits_total : int;
  misses_total : int;
  hit_ratio : float;
  timeout_circuit_open : int;
  timeout_circuit_tracked : int;
  entries_truncated_to : int;
  entry_details : cache_entry_stat list;
}

let max_query_depth = Graphql_schema_meta.max_query_depth
let planning_cache_ttl_s = 60.0
let harness_health_cache_ttl_s = 60.0
let harness_health_cache_max_entries = 64
let workspace_memory_cache_ttl_s = 60.0
let workspace_memory_cache_max_entries = 64
let validated_doc_cache_max_entries = 128
let validated_doc_cache_max_query_bytes = 32_768
let response_cache_max_entries = 32
let response_cache_max_total_bytes = 4 * 1024 * 1024
let response_cache_max_entry_bytes = 1024 * 1024
let response_cache_max_vars_bytes = 4096
let response_preencode_inline_max_bytes = 2048

(* ------------------------------------------------------------------------- *)
(* Declarative field / Node-type permission table (RFC #57418 §3.2 & §6.3)   *)
(* ------------------------------------------------------------------------- *)

(* Who may enter a field. [Holds] asks the role the caller has; [Owns_provider]
   and [Owns_keeper] ask whether the caller manages providers or Keepers of
   their own, which no role permission says: a [Player] and a service hold
   [CanReadState] and own none. *)
type field_gate =
  | Holds of Masc_domain.permission
  | Owns_provider
  | Owns_keeper

let field_permissions : (string * string * field_gate) list =
  [ ("Query", "node", Holds Masc_domain.CanReadState)
  ; ("Query", "planning", Holds Masc_domain.CanReadState)
  ; ("Query", "goals", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperGroups", Holds Masc_domain.CanReadState)
  ; ("Query", "verificationRuns", Holds Masc_domain.CanReadState)
  ; ("Query", "verificationRocq", Holds Masc_domain.CanReadState)
  ; ("Query", "verificationEvidence", Holds Masc_domain.CanAdmin)
  ; ("Query", "verificationSummary", Holds Masc_domain.CanReadState)
  ; ("Query", "verificationRequests", Holds Masc_domain.CanReadState)
  ; ("Query", "goalVerificationRuns", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeObservables", Holds Masc_domain.CanReadState)
  ; ("Query", "mcpClients", Holds Masc_domain.CanReadState)
  ; ("Query", "repositories", Holds Masc_domain.CanReadState)
  ; ("Query", "workspaceMemoryLedger", Holds Masc_domain.CanReadState)
  ; ("Query", "cacheStats", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeDefaults", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeResolved", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeAccounts", Holds Masc_domain.CanAdmin)
  ; ("Query", "presets", Holds Masc_domain.CanReadState)
  ; ("Query", "preset", Holds Masc_domain.CanReadState)
  ; ("Query", "skills", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeMetrics", Holds Masc_domain.CanAdmin)
  ; ("Query", "gateConnectors", Holds Masc_domain.CanReadState)
  (* Every Keeper's learned names, private channels included, with no record
     of who saw them: only the operator who binds channels reads them (RFC
     the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
     D1). *)
  ; ("Query", "gateConnectorNames", Holds Masc_domain.CanAdmin)
  ; ("Query", "keeperBoardAttention", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperWaitingInventory", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperToolStats", Holds Masc_domain.CanReadState)
  (* Reads of one Keeper's records: the resolver's per-Keeper read judge
     decides which Keepers the caller sees, as for the REST read of the same
     record. *)
  ; ("Query", "keeperToolCalls", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperToolCallsByExecutionIds", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperTurnRecords", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperFailedTurns", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperCheckpoints", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperPromptCaptures", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeConfigRaw", Holds Masc_domain.CanAdmin)
  ; ("Query", "runtimeParams", Holds Masc_domain.CanReadState)
  ; ("Query", "laneRuns", Holds Masc_domain.CanAdmin)
  ; ("Query", "laneRunsPage", Holds Masc_domain.CanAdmin)
  ; ("Query", "laneRun", Holds Masc_domain.CanAdmin)
  ; ("Query", "keeperMetrics", Holds Masc_domain.CanReadState)
  ; ("Query", "taskLoop", Holds Masc_domain.CanReadState)
  ; ("Query", "publishedArtifactChecks", Holds Masc_domain.CanAdmin)
  ; ("Query", "workspaceMemoryContext", Holds Masc_domain.CanReadState)
  ; ("Query", "harnessHealth", Holds Masc_domain.CanReadState)
  ; ("Query", "gateToolEvents", Holds Masc_domain.CanReadState)
  ; ("Query", "dashboardGate", Holds Masc_domain.CanReadState)
  ; ("Query", "candleLedger", Holds Masc_domain.CanReadState)
  ; ("Query", "goalCandle", Holds Masc_domain.CanAdmin)
  ; ("Query", "dashboardLogs", Holds Masc_domain.CanAdmin)
  ; ("Query", "keeperSandboxLogs", Holds Masc_domain.CanReadState)
  (* Keeper Memory rows are private reads. The resolver's per-Keeper read judge
     decides who sees them, as the REST routes do, so the table asks for no
     more than CanReadState. *)
  ; ("Query", "keeperMemoryFacts", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperMemoryJournal", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperMemoryOsInternals", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperPersonalMemory", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperMemoryHealth", Holds Masc_domain.CanReadState)
  ; ("Query", "memoryDiff", Holds Masc_domain.CanReadState)
  ; ("Query", "goalConfirmation", Holds Masc_domain.CanAdmin)
  ; ("Query", "configSchema", Holds Masc_domain.CanAdmin)
  ; ("Query", "taskInspection", Holds Masc_domain.CanReadState)
  ; ("Query", "setupInventory", Holds Masc_domain.CanAdmin)
  ; ("Query", "dashboardShell", Holds Masc_domain.CanReadState)
  ; ("Query", "hostDisk", Holds Masc_domain.CanReadState)
  ; ("Query", "sharedStorage", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStorageCandidates", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStorageAddons", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStoragePresets", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStorageEntries", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStorageFile", Holds Masc_domain.CanAdmin)
  ; ("Query", "toolQuality", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperEfficiency", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperGatewaySpend", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperCosts", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeProbe", Holds Masc_domain.CanReadState)
  ; ("Query", "toolSeries", Holds Masc_domain.CanReadState)
  ; ("Query", "modelsMetrics", Holds Masc_domain.CanReadState)
  ; ("Query", "tasks", Holds Masc_domain.CanReadState)
  ; ("Query", "repositoryPulls", Holds Masc_domain.CanReadState)
  ; ("Query", "tuiPreferences", Holds Masc_domain.CanReadState)
  ; ("Query", "patchbay", Holds Masc_domain.CanReadState)
  ; ("Query", "patchbayDock", Holds Masc_domain.CanBroadcast)
  ; ("Query", "patchbayDockTargets", Holds Masc_domain.CanBroadcast)
  ; ("Query", "patchbayDraft", Holds Masc_domain.CanReadState)
  ; ("Query", "patchbayReseat", Holds Masc_domain.CanReadState)
  ; ("Query", "patchbayCablePassages", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperIdentityConnections", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperAddonSubscriptions", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperToolApprovals", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperLateApprovalAttempts", Holds Masc_domain.CanAdmin)
  ; ("Query", "prompts", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperToolApprovalModes", Holds Masc_domain.CanReadState)
  ; ("Query", "boardHearths", Holds Masc_domain.CanReadState)
  ; ("Query", "boardSubBoards", Holds Masc_domain.CanReadState)
  ; ("Query", "boardPost", Holds Masc_domain.CanReadState)
  ; ("Query", "boardPosts", Holds Masc_domain.CanReadState)
  ; ("Query", "asyncRequests", Holds Masc_domain.CanAdmin)
  ; ("Query", "wikiIndex", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiLog", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiLint", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiPage", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiPages", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiSearch", Holds Masc_domain.CanReadState)
  ; ("Query", "worldMemory", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperAsks", Holds Masc_domain.CanReadState)
  ; ("Query", "scheduledAutomation", Holds Masc_domain.CanReadState)
  ; ("Query", "publishedArtifacts", Holds Masc_domain.CanReadState)
  ; ("Query", "publishedArtifact", Holds Masc_domain.CanReadState)
  ; ("Query", "sandboxes", Holds Masc_domain.CanAdmin)
  ; ("Query", "keeperSandbox", Holds Masc_domain.CanReadState)
  ; ("Query", "keepers", Holds Masc_domain.CanBroadcast)
  ; ("Query", "keeperTurns", Holds Masc_domain.CanReadState)
  ; ("Query", "dashboardTools", Holds Masc_domain.CanReadState)
  ; ("Query", "providerUsageHistory", Holds Masc_domain.CanAdmin)
  ; ("Query", "laneAddons", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonAsks", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonPackageCatalog", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonPackagePreview", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonDeclaration", Holds Masc_domain.CanAdmin)
  ; ("Query", "laneAddonSlice", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonActionStatus", Holds Masc_domain.CanReadState)
  ; ("Node", "Goal", Holds Masc_domain.CanReadState)
  ; ("Node", "McpClient", Holds Masc_domain.CanReadState)
  ; ("Node", "Task", Holds Masc_domain.CanReadState)
  ; ("Node", "VerificationRun", Holds Masc_domain.CanReadState)
  ; ("Node", "KeeperGroup", Holds Masc_domain.CanReadState)
  ; ("Node", "GoalVerificationReviewRun", Holds Masc_domain.CanReadState)
  ; ("Node", "KeeperToolApproval", Holds Masc_domain.CanReadState)
  ; ("Node", "WikiPage", Holds Masc_domain.CanReadState)
  ; ("Query", "personIntegrations", Owns_provider)
  ; ("Query", "personalKeepers", Owns_keeper)
  ; ("Query", "providerAccounts", Owns_provider)
  ; ("Mutation", "saveWikiPage", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "savePatch", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "deletePatch", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "saveKeeperGroup", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "deleteKeeperGroup", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "uploadCheckHarness", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "cancelCheckRun", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "setKeeperGroup", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "generateLaneCover", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "changeSharedStorageGrant", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "changeSharedStorageAddonGrant", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "registerSharedStoragePreset", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "removeSharedStorage", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "registerSharedStorageS3", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "testSharedStorageS3", Holds Masc_domain.CanAdmin)
  (* Web Push carries the operator's own Keepers' waits, so only an
     administrator saves, lists or removes a browser. *)
  ; ("Query", "webPushKey", Holds Masc_domain.CanAdmin)
  ; ("Query", "webPushSubscriptions", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "saveWebPushSubscription", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "deleteWebPushSubscription", Holds Masc_domain.CanAdmin)
  ]

(* ------------------------------------------------------------------------- *)
(* Global Relay Node identifiers                                             *)
(* ------------------------------------------------------------------------- *)

(* The object types that implement [Node]. [node(id:)] matches on this type,
   so a new constructor does not compile until it has a refetch branch. *)
type node_type =
  | Goal_node
  | Mcp_client_node
  | Task_node
  | Verification_run_node
  | Keeper_group_node
  | Goal_verification_review_run_node
  | Keeper_tool_approval_node
  | Wiki_page_node
[@@deriving enumerate]

let all_node_types = all_of_node_type

(* The GraphQL type name, which is also the prefix inside the global id: an
   id names the [__typename] that [node(id:)] returns for it. *)
let node_type_name = function
  | Goal_node -> "Goal"
  | Mcp_client_node -> "McpClient"
  | Task_node -> "Task"
  | Verification_run_node -> "VerificationRun"
  | Keeper_group_node -> "KeeperGroup"
  | Goal_verification_review_run_node -> "GoalVerificationReviewRun"
  | Keeper_tool_approval_node -> "KeeperToolApproval"
  | Wiki_page_node -> "WikiPage"

let encode_global_id node_type raw_id =
  Base64.encode_string (node_type_name node_type ^ ":" ^ raw_id)

let keeper_group_domain_id = function
  | Some name -> "named:" ^ name
  | None -> "ungrouped"

let parse_keeper_group_domain_id raw =
  if String.equal raw "ungrouped" then Some None
  else if String.starts_with ~prefix:"named:" raw then
    let name = String.sub raw 6 (String.length raw - 6) in
    if String.length name > 0 then Some (Some name) else None
  else None

let keeper_group_node_id group_name =
  encode_global_id Keeper_group_node (keeper_group_domain_id group_name)

let decode_global_id encoded =
  match Base64.decode encoded with
  | Error _ -> None
  | Ok decoded ->
      (match String.index_opt decoded ':' with
       | None -> None
       | Some idx ->
           let type_name = String.sub decoded 0 idx in
           let raw_id =
             String.sub decoded (idx + 1) (String.length decoded - idx - 1)
           in
           (match
              List.find_opt
                (fun node_type ->
                  String.equal (node_type_name node_type) type_name)
                all_node_types
            with
            | None -> None
            | Some node_type ->
                if String.length raw_id > 0 then Some (node_type, raw_id)
                else None))

(* ------------------------------------------------------------------------- *)
(* Payload-free enum projections                                             *)
(*                                                                           *)
(* graphql 0.14.0 compares enum values with physical equality (==), so every *)
(* type given to Schema.enum MUST contain only 0-argument constructors.      *)
(* ------------------------------------------------------------------------- *)

type unavailable_reason_kind =
  | Ur_missing_after_init
  | Ur_unreadable
  | Ur_nonregular
  | Ur_not_json
  | Ur_schema_rejected
[@@deriving enumerate]

let unavailable_reason_kind_of = function
  | Goal_store.Missing_after_init -> Ur_missing_after_init
  | Goal_store.Unreadable _ -> Ur_unreadable
  | Goal_store.Nonregular _ -> Ur_nonregular
  | Goal_store.Not_json _ -> Ur_not_json
  | Goal_store.Schema_rejected _ -> Ur_schema_rejected

let unavailable_reason_kind_name = function
  | Ur_missing_after_init -> "MISSING_AFTER_INIT"
  | Ur_unreadable -> "UNREADABLE"
  | Ur_nonregular -> "NONREGULAR"
  | Ur_not_json -> "NOT_JSON"
  | Ur_schema_rejected -> "SCHEMA_REJECTED"

type mirror_status_kind =
  | Ms_absent
  | Ms_unreadable
  | Ms_nonregular
  | Ms_decodes
  | Ms_rejected
[@@deriving enumerate]

let mirror_status_kind_of = function
  | Goal_store.Mirror_absent -> Ms_absent
  | Goal_store.Mirror_unreadable _ -> Ms_unreadable
  | Goal_store.Mirror_nonregular _ -> Ms_nonregular
  | Goal_store.Mirror_decodes _ -> Ms_decodes
  | Goal_store.Mirror_rejected _ -> Ms_rejected

let mirror_status_kind_name = function
  | Ms_absent -> "MIRROR_ABSENT"
  | Ms_unreadable -> "MIRROR_UNREADABLE"
  | Ms_nonregular -> "MIRROR_NONREGULAR"
  | Ms_decodes -> "MIRROR_DECODES"
  | Ms_rejected -> "MIRROR_REJECTED"

type reset_step_kind =
  | Rs_repair_field
  | Rs_reset_goal_store
  | Rs_restore_permission
  | Rs_inspect_path
[@@deriving enumerate]

let reset_step_kind_of = function
  | Goal_store.Repair_field _ -> Rs_repair_field
  | Goal_store.Reset_goal_store -> Rs_reset_goal_store
  | Goal_store.Restore_permission -> Rs_restore_permission
  | Goal_store.Inspect_path -> Rs_inspect_path

let reset_step_kind_name = function
  | Rs_repair_field -> "REPAIR_FIELD"
  | Rs_reset_goal_store -> "RESET_GOAL_STORE"
  | Rs_restore_permission -> "RESTORE_PERMISSION"
  | Rs_inspect_path -> "INSPECT_PATH"


type authority_kind =
  | Ak_system_llm_agent
  | Ak_human_operator
[@@deriving enumerate]

let authority_kind_name = function
  | Ak_system_llm_agent -> "SYSTEM_LLM_AGENT"
  | Ak_human_operator -> "HUMAN_OPERATOR"

let authority_kind_of_stored_string = function
  | "system_llm_agent" -> Ok Ak_system_llm_agent
  | "human_operator" -> Ok Ak_human_operator
  | other ->
      Error
        (Gql_field_error.Failed
           (Printf.sprintf "unknown stored authority_kind: %s" other))

let goal_phase_kind_name = function
  | Goal_phase.Kind.Executing -> "EXECUTING"
  | Goal_phase.Kind.Verifying -> "VERIFYING"
  | Goal_phase.Kind.Awaiting_confirmation -> "AWAITING_CONFIRMATION"
  | Goal_phase.Kind.Completed -> "COMPLETED"
  | Goal_phase.Kind.Dropped -> "DROPPED"
  | Goal_phase.Kind.Paused -> "PAUSED"
  | Goal_phase.Kind.Blocked -> "BLOCKED"

type graphql_resumable_phase =
  | Grp_executing
  | Grp_verifying
  | Grp_awaiting_confirmation
[@@deriving enumerate]

let graphql_resumable_phase_of = function
  | Goal_phase.Resume_executing -> Grp_executing
  | Goal_phase.Resume_verifying -> Grp_verifying
  | Goal_phase.Resume_awaiting_confirmation -> Grp_awaiting_confirmation

let graphql_resumable_phase_name = function
  | Grp_executing -> "EXECUTING"
  | Grp_verifying -> "VERIFYING"
  | Grp_awaiting_confirmation -> "AWAITING_CONFIRMATION"

type graphql_measure_direction =
  | Gmd_at_least
  | Gmd_at_most
[@@deriving enumerate]

let graphql_measure_direction_of = function
  | Goal_measure.At_least -> Gmd_at_least
  | Goal_measure.At_most -> Gmd_at_most

let graphql_measure_direction_name = function
  | Gmd_at_least -> "AT_LEAST"
  | Gmd_at_most -> "AT_MOST"

type goal_activity_source =
  | Gas_task
  | Gas_approval
  | Gas_runtime
  | Gas_goal_metadata
  | Gas_multiple
[@@deriving enumerate]

let goal_activity_source_name = function
  | Gas_task -> "TASK"
  | Gas_approval -> "APPROVAL"
  | Gas_runtime -> "RUNTIME"
  | Gas_goal_metadata -> "GOAL_METADATA"
  | Gas_multiple -> "MULTIPLE"

type verification_tool_disposition =
  | Vtd_completed
  | Vtd_deferred
  | Vtd_failed
[@@deriving enumerate]

let verification_tool_disposition_of = function
  | Tool_result.Completed () -> Vtd_completed
  | Tool_result.Deferred () -> Vtd_deferred
  | Tool_result.Failed () -> Vtd_failed

let verification_tool_disposition_name = function
  | Vtd_completed -> "COMPLETED"
  | Vtd_deferred -> "DEFERRED"
  | Vtd_failed -> "FAILED"

type verification_infrastructure_stage =
  | Vis_review_preparation
  | Vis_lookup_surface
[@@deriving enumerate]

let verification_infrastructure_stage_of = function
  | Verification_run_registry.Review_preparation -> Vis_review_preparation
  | Verification_run_registry.Lookup_surface -> Vis_lookup_surface

let verification_infrastructure_stage_name = function
  | Vis_review_preparation -> "REVIEW_PREPARATION"
  | Vis_lookup_surface -> "LOOKUP_SURFACE"

type goal_verification_review_kind =
  | Gvrk_proof
[@@deriving enumerate]

let goal_verification_review_kind_of = function
  | Goal_verification_run_registry.Proof -> Gvrk_proof

let goal_verification_review_kind_name = function
  | Gvrk_proof -> "PROOF"

type goal_evaluated_verdict_decision =
  | Gevd_approved
  | Gevd_rejected
[@@deriving enumerate]

let goal_evaluated_verdict_decision_name = function
  | Gevd_approved -> "APPROVED"
  | Gevd_rejected -> "REJECTED"

type graphql_agent_status =
  | Gas_active
  | Gas_busy
  | Gas_listening
  | Gas_inactive
[@@deriving enumerate]

let graphql_agent_status_of = function
  | Masc_domain.Active -> Gas_active
  | Masc_domain.Busy -> Gas_busy
  | Masc_domain.Listening -> Gas_listening
  | Masc_domain.Inactive -> Gas_inactive

let graphql_agent_status_name = function
  | Gas_active -> "ACTIVE"
  | Gas_busy -> "BUSY"
  | Gas_listening -> "LISTENING"
  | Gas_inactive -> "INACTIVE"

type graphql_mcp_client_source =
  | Gmcs_agent_record
  | Gmcs_workspace_state
  | Gmcs_keeper_registry
[@@deriving enumerate]

let graphql_mcp_client_source_of = function
  | Workspace.Agent_record -> Gmcs_agent_record
  | Workspace.Workspace_state -> Gmcs_workspace_state
  | Workspace.Keeper_registry -> Gmcs_keeper_registry

let graphql_mcp_client_source_name = function
  | Gmcs_agent_record -> "AGENT_RECORD"
  | Gmcs_workspace_state -> "WORKSPACE_STATE"
  | Gmcs_keeper_registry -> "KEEPER_REGISTRY"

let cache_ready_state_name = function
  | Cache_fresh -> "FRESH"
  | Cache_stale -> "STALE"
  | Cache_expired -> "EXPIRED"

type task_loop_window =
  | Tlw_day
  | Tlw_week
  | Tlw_month
[@@deriving enumerate]

let task_loop_window_name = function
  | Tlw_day -> "DAY"
  | Tlw_week -> "WEEK"
  | Tlw_month -> "MONTH"

let days_of_task_loop_window = function
  | Tlw_day -> 1
  | Tlw_week -> 7
  | Tlw_month -> 30

type harness_rail_status =
  | Hrs_healthy
  | Hrs_warning
  | Hrs_stale
  | Hrs_idle
[@@deriving enumerate]

let harness_rail_status_name = function
  | Hrs_healthy -> "HEALTHY"
  | Hrs_warning -> "WARNING"
  | Hrs_stale -> "STALE"
  | Hrs_idle -> "IDLE"

type harness_evaluation_gate =
  | Heg_structured_tool
  | Heg_invalid_verdict
  | Heg_evaluator_unavailable
[@@deriving enumerate]

let harness_evaluation_gate_of = function
  | Task.Anti_rationalization.Structured_tool -> Heg_structured_tool
  | Task.Anti_rationalization.Invalid_verdict -> Heg_invalid_verdict
  | Task.Anti_rationalization.Evaluator_unavailable ->
      Heg_evaluator_unavailable

let harness_evaluation_gate_name = function
  | Heg_structured_tool -> "STRUCTURED_TOOL"
  | Heg_invalid_verdict -> "INVALID_VERDICT"
  | Heg_evaluator_unavailable -> "EVALUATOR_UNAVAILABLE"

let harness_evaluation_gate_of_stored_string = function
  | "structured_tool" -> Ok Heg_structured_tool
  | "invalid_verdict" -> Ok Heg_invalid_verdict
  | "evaluator_unavailable" -> Ok Heg_evaluator_unavailable
  | other -> Error (Printf.sprintf "unknown stored gate: %s" other)

type verification_run_unavailable_reason = Vru_absent [@@deriving enumerate]

let verification_run_unavailable_reason_name = function
  | Vru_absent -> "ABSENT"

type goal_measurement_unavailable_reason =
  | Gmur_source_unavailable
  | Gmur_evidence_unresolvable
[@@deriving enumerate]

let goal_measurement_unavailable_reason_name = function
  | Gmur_source_unavailable -> "SOURCE_UNAVAILABLE"
  | Gmur_evidence_unresolvable -> "EVIDENCE_UNRESOLVABLE"

type goal_measurement_unavailable_view = {
  reason : goal_measurement_unavailable_reason;
  detail : string;
}

type harness_verdict_decision =
  | Hvd_approve
  | Hvd_reject
[@@deriving enumerate]

let harness_verdict_decision_and_reason = function
  | Task.Anti_rationalization.Approve reason -> (Hvd_approve, reason)
  | Task.Anti_rationalization.Reject { reason; flaws = _ } -> (Hvd_reject, reason)

let harness_verdict_decision_name = function
  | Hvd_approve -> "APPROVE"
  | Hvd_reject -> "REJECT"

(* ------------------------------------------------------------------------- *)
(* Internal projection records                                               *)
(* ------------------------------------------------------------------------- *)

type task_backlog_counts = {
  todo : int;
  claimed : int;
  in_progress : int;
  awaiting_verification : int;
  done_count : int;
  cancelled : int;
}

type planning_snapshot = {
  generated_at : string;
  goals : Goal_store.goal list;
  rollup : Goal_store.rollup;
  task_backlog : task_backlog_counts;
}

type cached_entry = {
  cached_at : float;
  pc_entry_id : int;
  snapshot : planning_snapshot;
}

type criterion_review_payload = {
  request_id : string;
  criterion_revision : string;
  text : string option;
}

type criterion_review_view =
  | Criterion_review_unavailable of string
  | Criterion_review_unchecked
  | Criterion_review_pending of criterion_review_payload
  | Criterion_review_dispatching of criterion_review_payload
  | Criterion_review_execution_unknown of criterion_review_payload
  | Criterion_review_judgment_pending of criterion_review_payload
  | Criterion_review_deferred of criterion_review_payload
  | Criterion_review_superseded of criterion_review_payload
  | Criterion_review_viable of criterion_review_payload
  | Criterion_review_needs_revision of criterion_review_payload

type awaiting_timing_view = {
  creation_to_proof_seconds : float option;
  proven_at : string option;
}

type confirmed_timing_view = {
  creation_to_proof_seconds : float option;
  proof_to_confirmation_seconds : float option;
}

type confirmation_timing_view =
  | Timing_awaiting_operator of awaiting_timing_view
  | Timing_confirmed of confirmed_timing_view

type proof_pending_view = {
  request_id : string;
  requested_at : string;
  criterion : Goal_store.criterion;
}

type proof_proven_view = {
  verdict : Goal_verification.verdict;
  timing : confirmation_timing_view option;
}

type proof_refuted_view = {
  verdict : Goal_verification.verdict;
  reason : string option;
}

type human_confirmed_view = {
  verdict : Goal_verification.verdict;
  operator_id : string;
  confirmed_at : string;
  timing : confirmation_timing_view option;
}

type verification_record_view = {
  goal : Goal_store.goal;
  record : Goal_verification.record;
}

type goal_linked_task_summary_view = {
  total : int;
  done_count : int;
  open_count : int;
  terminal : int;
  awaiting_verification : int;
  cancelled : int;
  unassigned : int;
}

type goal_links_entry = {
  linked_tasks : Masc_domain.task list;
  linked_approvals : Yojson.Safe.t list;
  summary : goal_linked_task_summary_view;
  pending_approval_count : int;
  linked_keeper_names : string list;
}

type goal_links_table = {
  keeper_metas : Keeper_meta_contract.keeper_meta list;
  entries : goal_links_entry StringMap.t;
}

type goal_activity_observed_view = {
  source : goal_activity_source;
  last_activity_at : string;
  stagnation_seconds : int;
  latest_keeper_ref : string option;
  latest_turn_ref : int option;
}

type goal_activity_view =
  | Activity_observed of goal_activity_observed_view
  | Activity_unavailable of string

type goal_task_links_unavailable_view = {
  detail : string;
  goals : Goal_store.goal list;
}

type goals_snapshot = {
  generated_at : string;
  goals : Goal_store.goal list;
  pending_approvals_total : int;
  rollup : Goal_store.rollup;
}

type mcp_clients_snapshot = {
  mcp_generated_at : string;
  mcp_clients : (Masc_domain.agent * Workspace.agent_source) list;
  mcp_read_failures : string list;
}

type keeper_group_row = Keeper_types_profile.keeper_group = {
  group_name : string option;
  keepers : string list;
}

type keeper_groups_snapshot = {
  groups : keeper_group_row list;
  configured_keeper_names : string list;
}

let load_keeper_groups_snapshot (config : Workspace_utils.config) :
    keeper_groups_snapshot =
  let snapshot =
    Keeper_types_profile.read_keeper_profile_snapshot ~base_path:config.base_path
  in
  let configured_keeper_names =
    Keeper_types_profile.snapshot_configured_keeper_names snapshot
  in
  let groups =
    Keeper_types_profile.snapshot_keeper_groups snapshot
      configured_keeper_names
  in
  { groups; configured_keeper_names }

type memoized_goals = {
  mg_goals : Goal_store.goal list;
  mg_by_id : Goal_store.goal StringMap.t;
}

type memoized_tasks = {
  mt_tasks : Masc_domain.task list;
  mt_by_id : Masc_domain.task StringMap.t;
  mt_unanswered_by_task_id : Workspace.unanswered_rejection StringMap.t;
}

type memoized_verification_runs = {
  mvr_runs : Verification_run_registry.run list;
  mvr_by_id : Verification_run_registry.run StringMap.t;
}

type memoized_goal_verification_runs = {
  mgvr_rows : Goal_verification_run_registry.row list;
  mgvr_reviews_by_id : Goal_verification_run_registry.run StringMap.t;
}

type memoized_lane_runs = {
  mlr_generated_at : string;
  mlr_exact_runs : Exact_lane_run_registry.run list;
  mlr_verification_runs : Verification_run_registry.run list;
  mlr_goal_verification_runs : Goal_verification_run_registry.run list;
  mlr_details : (string, Retained_lane_runs.lookup_result) Hashtbl.t;
}

type memoized_keeper_groups = {
  mkg_snapshot : keeper_groups_snapshot;
  mkg_named : keeper_group_row StringMap.t;
  mkg_ungrouped : keeper_group_row option;
  mkg_by_keeper : keeper_group_row StringMap.t;
}

let memo_load_observer : (string -> unit) option Atomic.t = Atomic.make None

let observe_memo_load label =
  Option.iter (fun observe -> observe label) (Atomic.get memo_load_observer)

let memoize (label : string) (slot : 'a option ref) (f : unit -> 'a) : 'a =
  match !slot with
  | Some v -> v
  | None ->
      observe_memo_load label;
      let v = f () in
      slot := Some v;
      v

type backing_cache_stamp =
  | Stamp_planning of { base_path : string; gen : int; entry_id : int }
  | Stamp_workspace_memory_ledger of {
      base_path : string;
      gen : int;
      entry_id : int;
    }
  | Stamp_workspace_memory_context of {
      base_path : string;
      gen : int;
      entry_id : int;
    }
  | Stamp_harness_health of {
      base_path : string;
      since : string option;
      until : string option;
      gen : int;
      entry_id : int;
    }

let backing_entry_id_counter : int Atomic.t = Atomic.make 1

let next_backing_entry_id () = Atomic.fetch_and_add backing_entry_id_counter 1

type live_ctx = {
  workspace_config : Workspace_utils.config;
  candle_request : Graphql_candle.request;
  caller : Auth_gate.authenticated;
  read_cache_stats : (unit -> cache_stats_snapshot) option;
  (* The cost window over the workspace's Keepers, for a window the caller
     named in minutes. [None] when the entry point did not supply one; a field
     that reads it then fails instead of answering no Keepers. The reader
     refuses a window outside its range. *)
  keeper_costs :
    (window_minutes:int -> (Keeper_cost_view.t, string) result) option;
  (* The runtime reachability probe the server's probe loop last found, and how
     a read stands against it. [None] when the entry point did not supply one;
     a field that reads it then fails instead of answering no runtimes. [force]
     asks the loop for a new probe and still answers the value it has. *)
  runtime_probe : (force:bool -> Runtime_probe_view.envelope) option;
  (* The tool-call series for the last [since_hours] hours in buckets of
     [width], optionally shifted to [utc_offset_min] and filtered to
     [tool_name]. [None] when the entry point did not supply one; a field that
     reads it then fails instead of answering an empty series. *)
  tool_series :
    (since_hours:float ->
     width:Tool_metrics_series.width ->
     ?utc_offset_min:int ->
     ?tool_name:string ->
     unit ->
     (Tool_metrics_series.t, string) result)
    option;
  (* The per-model inference metrics for the last [window_minutes] minutes in
     buckets of [bucket_minutes], refused when either is out of bounds. [None]
     when the entry point did not supply one; a field that reads it then fails
     instead of answering no models. *)
  models_metrics :
    (window_minutes:int ->
     bucket_minutes:int ->
     (Model_inference_metrics.aggregate, string) result)
    option;
  (* Whether the caller may read one Keeper's private records. [None] when the
     entry point did not supply a judge; a field that lists per-Keeper rows
     then fails instead of listing every Keeper's. *)
  reads_keeper : (string -> bool) option;
  (* The Board reader of the caller: which posts the caller may read. [None]
     when the entry point did not supply one; a field that reads the Board
     then fails instead of reading it as anyone. *)
  board_reader : Masc_board_handlers.Board_access.reader option;
  (* The authorization state the request was judged against. [None] when the
     entry point did not supply it; a field that reads a person's own records
     from it then fails instead of reading no records. *)
  authz_state : Authz_state.t option;
  observer_instance_id : string;
  sandbox_request : Graphql_sandboxes.fleet_request;
  criterion_review_lookup : (Goal_store.goal -> criterion_review_view) Lazy.t;
  verification_lookup :
    (Goal_store.goal -> (verification_record_view, string) result) Lazy.t;
  pending_approvals_lookup :
    (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result
    Lazy.t;
  runtime_tools_usage_request : Graphql_runtime_tools_usage.request Lazy.t;
  lane_addons_request : Graphql_lane_addons.request;
  goal_links_lookup : (goal_links_table, string) result Lazy.t;
  goal_activity_lookup : (Goal_store.goal -> goal_activity_view, string) result Lazy.t;
  measurement_lookup : (Goal_measurement.t list, string) result Lazy.t;
  goals_cache : (memoized_goals, Goal_store.unavailable) result option ref;
  tasks_cache : (memoized_tasks, string) result option ref;
  task_goal_map_cache :
    (string list Workspace_goal_index.Task_id_map.t, string) result option ref;
  verification_rocq_cache : (Graphql_rocq.snapshot, string) result option ref;
  verification_runs_cache : memoized_verification_runs option ref;
  goal_verification_runs_cache : memoized_goal_verification_runs option ref;
  lane_runs_cache : memoized_lane_runs option ref;
  keeper_groups_cache : memoized_keeper_groups option ref;
  entity_edge_resolutions : int ref;
  response_cache_stamps : backing_cache_stamp list ref;
  response_cache_taint : bool ref;
}

let record_backing_stamp (live : live_ctx) (stamp : backing_cache_stamp) =
  live.response_cache_stamps := stamp :: !(live.response_cache_stamps)

let taint_response_cache (live : live_ctx) =
  live.response_cache_taint := true

type ctx =
  | Introspection_only
  | Live of live_ctx

(* ------------------------------------------------------------------------- *)
(* Lock-free domain value cache (invalidated on Goal / Task mutations)       *)
(* ------------------------------------------------------------------------- *)

type planning_cache_state = {
  pc_gen : int;
  pc_entries : cached_entry StringMap.t;
}

let planning_cache : planning_cache_state Atomic.t =
  Atomic.make { pc_gen = 0; pc_entries = StringMap.empty }

let rec atomic_update_cache_committed f =
  let cur = Atomic.get planning_cache in
  match f cur with
  | None -> false
  | Some next ->
      if Atomic.compare_and_set planning_cache cur next then true
      else atomic_update_cache_committed f

let invalidate_planning_cache ?base_path () =
  ignore
    (atomic_update_cache_committed (fun cur ->
         let pc_entries =
           match base_path with
           | None -> StringMap.empty
           | Some path -> StringMap.remove path cur.pc_entries
         in
         Some { pc_gen = cur.pc_gen + 1; pc_entries }))

let compute_task_backlog_counts (tasks : Masc_domain.task list) :
    task_backlog_counts =
  List.fold_left
    (fun acc (task : Masc_domain.task) ->
      match task.task_status with
      | Masc_domain.Todo -> { acc with todo = acc.todo + 1 }
      | Masc_domain.Claimed _ -> { acc with claimed = acc.claimed + 1 }
      | Masc_domain.InProgress _ ->
          { acc with in_progress = acc.in_progress + 1 }
      | Masc_domain.AwaitingVerification _ ->
          { acc with awaiting_verification = acc.awaiting_verification + 1 }
      | Masc_domain.Done _ -> { acc with done_count = acc.done_count + 1 }
      | Masc_domain.Cancelled _ -> { acc with cancelled = acc.cancelled + 1 })
    {
      todo = 0;
      claimed = 0;
      in_progress = 0;
      awaiting_verification = 0;
      done_count = 0;
      cancelled = 0;
    }
    tasks

let compute_task_backlog config =
  compute_task_backlog_counts (Workspace.get_tasks_safe config)

let load_tasks_uncached (config : Workspace_utils.config) :
    (memoized_tasks, string) result =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      if not (Workspace.is_initialized config) then
        Ok
          {
            mt_tasks = [];
            mt_by_id = StringMap.empty;
            mt_unanswered_by_task_id = StringMap.empty;
          }
      else
        Result.map
          (fun (b : Masc_domain.backlog) ->
            let mt_by_id =
              List.fold_left
                (fun acc (t : Masc_domain.task) -> StringMap.add t.id t acc)
                StringMap.empty b.tasks
            in
            let mt_unanswered_by_task_id =
              let with_pending =
                List.fold_left
                  (fun acc (r : Masc_domain.pending_completion_rejection) ->
                    StringMap.add r.task_id
                      (Workspace.Rejection_awaiting_delivery r) acc)
                  StringMap.empty b.pending_completion_rejections
              in
              List.fold_left
                (fun acc (r : Masc_domain.pending_completion_rejection) ->
                  StringMap.add r.task_id (Workspace.Rejection_delivered r) acc)
                with_pending b.delivered_completion_rejections
            in
            { mt_tasks = b.tasks; mt_by_id; mt_unanswered_by_task_id })
          (Workspace_backlog.read_backlog_observation_r config))

let load_planning_cached (config : Workspace_utils.config) =
  let now = Time_compat.now () in
  let base_path = config.base_path in
  let state = Atomic.get planning_cache in
  match StringMap.find_opt base_path state.pc_entries with
  | Some entry
    when now >= entry.cached_at && now -. entry.cached_at <= planning_cache_ttl_s ->
      Ok
        ( entry.snapshot,
          Some
            (Stamp_planning
               { base_path; gen = state.pc_gen; entry_id = entry.pc_entry_id }) )
  | Some _ | None ->
      let start_gen = state.pc_gen in
      let read_started_at = Time_compat.now () in
      (match
         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
             match Goal_store.list_goals_result config () with
             | Error unavailable -> Error unavailable
             | Ok goals -> Ok (goals, compute_task_backlog config))
       with
       | Error unavailable ->
           invalidate_planning_cache ~base_path ();
           Error unavailable
       | Ok (goals, task_backlog) ->
           let snapshot : planning_snapshot =
             {
               generated_at = Masc_domain.now_iso ();
               goals;
               rollup = Goal_store.compute_rollup goals;
               task_backlog;
             }
           in
           let entry_id = next_backing_entry_id () in
           let committed =
             atomic_update_cache_committed (fun cur ->
                 if cur.pc_gen <> start_gen then None
                 else
                   match StringMap.find_opt base_path cur.pc_entries with
                   | Some existing when existing.cached_at > read_started_at ->
                       None
                   | Some _ | None ->
                       Some
                         {
                           pc_gen = cur.pc_gen;
                           pc_entries =
                             StringMap.add base_path
                               {
                                 cached_at = read_started_at;
                                 pc_entry_id = entry_id;
                                 snapshot;
                               }
                               cur.pc_entries;
                         })
           in
           let stamp =
             if committed then
               Some (Stamp_planning { base_path; gen = start_gen; entry_id })
             else None
           in
           Ok (snapshot, stamp))

(* ------------------------------------------------------------------------- *)
(* Per-request lazy ledger projections                                       *)
(* ------------------------------------------------------------------------- *)

let project_criterion_review records =
  match records with
  | Error err ->
      let detail = Goal_criterion_review.error_to_string err in
      fun _goal -> Criterion_review_unavailable detail
  | Ok rows ->
      let lookup = Goal_criterion_review.current_lookup rows in
      fun (goal : Goal_store.goal) ->
        (match lookup goal with
         | None -> Criterion_review_unchecked
         | Some record ->
             let (Goal_store.Criterion { revision; _ }) = record.criterion in
             let base = record.request_id, revision in
             (match record.phase with
              | Goal_criterion_review.Pending detail ->
                  let request_id, criterion_revision = base in
                  Criterion_review_pending
                    { request_id; criterion_revision; text = detail }
              | Goal_criterion_review.Dispatching _ ->
                  let request_id, criterion_revision = base in
                  Criterion_review_dispatching
                    { request_id; criterion_revision; text = None }
              | Goal_criterion_review.Execution_unknown { detail; _ } ->
                  let request_id, criterion_revision = base in
                  Criterion_review_execution_unknown
                    { request_id; criterion_revision; text = Some detail }
              | Goal_criterion_review.Judged _ ->
                  let request_id, criterion_revision = base in
                  Criterion_review_judgment_pending
                    { request_id; criterion_revision; text = None }
              | Goal_criterion_review.Deferred receipt ->
                  let request_id, criterion_revision = base in
                  Criterion_review_deferred
                    {
                      request_id;
                      criterion_revision;
                      text = receipt.result.fallback_reason;
                    }
              | Goal_criterion_review.Superseded _ ->
                  let request_id, criterion_revision = base in
                  Criterion_review_superseded
                    { request_id; criterion_revision; text = None }
              | Goal_criterion_review.Reviewed receipt -> (
                  let request_id, criterion_revision = base in
                  match receipt.result.verdict with
                  | Some (Task.Anti_rationalization.Approve r) ->
                      Criterion_review_viable
                        { request_id; criterion_revision; text = Some r }
                  | Some (Task.Anti_rationalization.Reject { reason = r; flaws = _ }) ->
                      Criterion_review_needs_revision
                        { request_id; criterion_revision; text = Some r }
                  | None ->
                      Criterion_review_deferred
                        {
                          request_id;
                          criterion_revision;
                          text = receipt.result.fallback_reason;
                        })))

let project_verification config =
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Goal_verification.load_records_by_goal_id_authoritative config)
  with
  | Error detail -> fun _goal -> Error detail
  | Ok by_id ->
      fun (goal : Goal_store.goal) ->
        let record =
          match Goal_store.Goal_id_map.find_opt goal.id by_id with
          | Some r -> r
          | None -> Goal_verification.default_record ~goal_id:goal.id
        in
        Ok { goal; record }

let empty_goal_links_entry =
  {
    linked_tasks = [];
    linked_approvals = [];
    summary =
      {
        total = 0;
        done_count = 0;
        open_count = 0;
        terminal = 0;
        awaiting_verification = 0;
        cancelled = 0;
        unassigned = 0;
      };
    pending_approval_count = 0;
    linked_keeper_names = [];
  }

let links_for_goal (table : goal_links_table) (goal_id : string) =
  match StringMap.find_opt goal_id table.entries with
  | Some entry -> entry
  | None -> empty_goal_links_entry

let summarize_linked_tasks (tasks : Masc_domain.task list) :
    goal_linked_task_summary_view =
  let total, done_count, open_count, terminal, awaiting, cancelled, unassigned =
    List.fold_left
      (fun (total, done_c, open_c, term_c, await_c, canc_c, unass_c)
           (task : Masc_domain.task) ->
        let assignee = Masc_domain.task_performer_of_status task.task_status in
        let done_c =
          if Masc_domain.task_status_is_done task.task_status then done_c + 1
          else done_c
        in
        let open_c, term_c =
          if Masc_domain.task_status_is_terminal task.task_status then
            (open_c, term_c + 1)
          else (open_c + 1, term_c)
        in
        let await_c =
          match task.task_status with
          | Masc_domain.AwaitingVerification _ -> await_c + 1
          | Masc_domain.Todo | Masc_domain.Claimed _
          | Masc_domain.InProgress _ | Masc_domain.Done _
          | Masc_domain.Cancelled _ ->
              await_c
        in
        let canc_c =
          match task.task_status with
          | Masc_domain.Cancelled _ -> canc_c + 1
          | Masc_domain.Todo | Masc_domain.Claimed _
          | Masc_domain.InProgress _ | Masc_domain.AwaitingVerification _
          | Masc_domain.Done _ ->
              canc_c
        in
        let unass_c =
          match assignee with None -> unass_c + 1 | Some _ -> unass_c
        in
        (total + 1, done_c, open_c, term_c, await_c, canc_c, unass_c))
      (0, 0, 0, 0, 0, 0, 0) tasks
  in
  {
    total;
    done_count;
    open_count;
    terminal;
    awaiting_verification = awaiting;
    cancelled;
    unassigned;
  }

let approval_goal_ids approval_json =
  let ids = Json_util.get_string_list approval_json "goal_ids" in
  let all_ids =
    match Json_util.get_string approval_json "goal_id" with
    | Some pending_goal_id -> pending_goal_id :: ids
    | None -> ids
  in
  StringSet.of_list all_ids

let project_goal_links config pending_approvals_lookup load_tasks =
  match Lazy.force pending_approvals_lookup with
  | Error err ->
      Error (Keeper_approval_queue_result.storage_error_to_string err)
  | Ok pending_approvals ->
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          match Workspace_goal_index.read_goal_task_links_authoritative_r config with
          | Error detail -> Error detail
          | Ok goal_task_links -> (
              match load_tasks () with
              | Error detail -> Error detail
              | Ok (mt : memoized_tasks) ->
                  let tasks = mt.mt_tasks in
                  let task_goal_index =
                    Workspace_goal_index.build_task_goal_index ~goal_task_links ()
                  in
                  let keeper_metas =
                    (match Keeper_meta_store.keeper_names_result config with
                     | Ok names -> names
                     | Error detail ->
                         Log.Keeper.warn "graphql goals: keeper names unread: %s" detail;
                         [])
                    |> List.filter_map (fun keeper_name ->
                           match Keeper_meta_store.read_meta config keeper_name with
                           | Ok (Some meta) -> Some meta
                           | Ok None | Error _ -> None)
                  in
                  let keeper_name_set =
                    List.fold_left
                      (fun acc (meta : Keeper_meta_contract.keeper_meta) ->
                        StringSet.add meta.name acc)
                      StringSet.empty keeper_metas
                  in
                  let tasks_by_goal_id =
                    List.fold_left
                      (fun acc (task : Masc_domain.task) ->
                        let goal_ids =
                          Option.value ~default:[]
                            (Hashtbl.find_opt task_goal_index task.id)
                          |> StringSet.of_list
                        in
                        StringSet.fold
                          (fun goal_id inner ->
                            let existing =
                              Option.value ~default:[] (StringMap.find_opt goal_id inner)
                            in
                            StringMap.add goal_id (task :: existing) inner)
                          goal_ids acc)
                      StringMap.empty tasks
                    |> StringMap.map List.rev
                  in
                  let approvals_by_goal_id =
                    List.fold_left
                      (fun acc approval_json ->
                        StringSet.fold
                          (fun goal_id inner ->
                            let existing =
                              Option.value ~default:[] (StringMap.find_opt goal_id inner)
                            in
                            StringMap.add goal_id (approval_json :: existing) inner)
                          (approval_goal_ids approval_json) acc)
                      StringMap.empty pending_approvals
                    |> StringMap.map List.rev
                  in
                  let all_goal_ids =
                    StringSet.union
                      (StringMap.fold
                         (fun k _ acc -> StringSet.add k acc)
                         tasks_by_goal_id StringSet.empty)
                      (StringMap.fold
                         (fun k _ acc -> StringSet.add k acc)
                         approvals_by_goal_id StringSet.empty)
                  in
                  let entries =
                    StringSet.fold
                      (fun goal_id acc ->
                        let linked_tasks =
                          Option.value ~default:[]
                            (StringMap.find_opt goal_id tasks_by_goal_id)
                        in
                        let linked_approvals =
                          Option.value ~default:[]
                            (StringMap.find_opt goal_id approvals_by_goal_id)
                        in
                        let summary = summarize_linked_tasks linked_tasks in
                        let linked_keeper_names =
                          linked_tasks
                          |> List.filter_map (fun (task : Masc_domain.task) ->
                                 match
                                   Masc_domain.task_performer_of_status task.task_status
                                 with
                                 | Some assignee
                                   when StringSet.mem assignee keeper_name_set ->
                                     Some assignee
                                 | Some _ | None -> None)
                          |> List.sort_uniq String.compare
                        in
                        StringMap.add goal_id
                          {
                            linked_tasks;
                            linked_approvals;
                            summary;
                            pending_approval_count = List.length linked_approvals;
                            linked_keeper_names;
                          }
                          acc)
                      all_goal_ids StringMap.empty
                  in
                  Ok { keeper_metas; entries }))

let read_keeper_runtime_trust_safe ~config
    ~(meta : Keeper_meta_contract.keeper_meta) =
  try Keeper_runtime_trust_snapshot.snapshot_json ~config ~meta with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      `Assoc
        [ ("snapshot_status", `String "unavailable")
        ; ("snapshot_error", `String (Printexc.to_string exn))
        ; ("latest_causal_event", `Null)
        ; ("causal_timeline", `List [])
        ]

let project_goal_activity config goal_links_lookup =
  match Lazy.force goal_links_lookup with
  | Error detail -> Ok (fun _goal -> Activity_unavailable detail)
  | Ok table ->
      let now_ts = Time_compat.now () in
      let keeper_metas_by_name =
        List.fold_left
          (fun acc (meta : Keeper_meta_contract.keeper_meta) ->
            StringMap.update meta.name
              (function Some _ as existing -> existing | None -> Some meta)
              acc)
          StringMap.empty table.keeper_metas
      in
      (* Only Keepers linked to at least one Goal can contribute to any Goal's
         activity lookup; load their latest receipt and runtime trust snapshot
         together off the main Eio domain. *)
      let linked_keeper_names =
        StringMap.fold
          (fun _ (entry : goal_links_entry) acc ->
            List.fold_left (fun s k -> StringSet.add k s) acc entry.linked_keeper_names)
          table.entries StringSet.empty
        |> StringSet.elements
      in
      let latest_receipts_by_keeper, runtime_trust_by_keeper =
        match linked_keeper_names with
        | [] -> (StringMap.empty, StringMap.empty)
        | _ :: _ ->
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                let receipts =
                  Keeper_execution_receipt.latest_json_by_keeper config
                    linked_keeper_names
                  |> List.fold_left
                       (fun acc (keeper_name, receipt) ->
                         StringMap.update keeper_name
                           (function Some _ as existing -> existing | None -> Some receipt)
                           acc)
                       StringMap.empty
                in
                let trusts =
                  List.fold_left
                    (fun acc keeper_name ->
                      match StringMap.find_opt keeper_name keeper_metas_by_name with
                      | None -> acc
                      | Some meta ->
                          let trust = read_keeper_runtime_trust_safe ~config ~meta in
                          StringMap.add keeper_name trust acc)
                    StringMap.empty linked_keeper_names
                in
                (receipts, trusts))
      in
      let runtime_trust_of keeper_name =
        StringMap.find_opt keeper_name runtime_trust_by_keeper
      in
      let trust_latest_event json =
        match Json_util.assoc_member_opt "latest_causal_event" json with
        | Some (`Assoc _ as event) -> Some event
        | Some _ | None -> None
      in
      let timestamped source values =
        values
        |> List.filter_map (fun raw ->
               Masc_domain.parse_iso8601_opt raw
               |> Option.map (fun ts -> (ts, raw, source)))
      in
      let lookup (goal : Goal_store.goal) : goal_activity_view =
        let entry = links_for_goal table goal.id in
        let direct_receipt_refs =
          entry.linked_keeper_names
          |> List.filter_map (fun keeper_name ->
                 StringMap.find_opt keeper_name latest_receipts_by_keeper
                 |> Option.map (fun receipt -> (keeper_name, receipt)))
        in
        let direct_runtime_trusts =
          entry.linked_keeper_names
          |> List.filter_map (fun keeper_name ->
                 runtime_trust_of keeper_name
                 |> Option.map (fun trust -> (keeper_name, trust)))
        in
        let task_values =
          List.map Masc_domain.task_last_transition_at entry.linked_tasks
        in
        let approval_values =
          entry.linked_approvals
          |> List.filter_map (fun json ->
                 Json_util.get_float json "requested_at"
                 |> Option.map Masc_domain.iso8601_of_unix_seconds)
        in
        let receipt_values =
          direct_receipt_refs
          |> List.filter_map (fun (_, receipt) ->
                 Json_util.get_string receipt "ended_at")
        in
        let runtime_values =
          direct_runtime_trusts
          |> List.filter_map (fun (_, trust) ->
                 Option.bind (trust_latest_event trust) (fun ev ->
                     Json_util.get_string ev "ts"))
        in
        let candidates =
          timestamped Gas_task task_values
          @ timestamped Gas_approval approval_values
          @ timestamped Gas_runtime (receipt_values @ runtime_values)
          @ timestamped Gas_goal_metadata [ goal.updated_at ]
          |> List.sort (fun (l, _, _) (r, _, _) -> Float.compare r l)
        in
        match candidates with
        | [] ->
            Activity_unavailable "No timestamp candidate parsed for this goal"
        | (latest_ts, raw, src) :: rest ->
            let latest_sources =
              src
              :: (rest
                  |> List.filter_map (fun (ts, _, cand_src) ->
                         if Float.equal ts latest_ts then Some cand_src else None))
              |> List.sort_uniq (fun a b ->
                     String.compare
                       (goal_activity_source_name a)
                       (goal_activity_source_name b))
            in
            let source =
              match latest_sources with
              | [ single ] -> single
              | [] | _ :: _ :: _ -> Gas_multiple
            in
            let stagnation_seconds =
              int_of_float (max 0.0 (now_ts -. latest_ts))
            in
            let receipt_refs =
              direct_receipt_refs
              |> List.filter_map (fun (keeper_name, receipt) ->
                     Option.bind (Json_util.get_string receipt "ended_at")
                       Masc_domain.parse_iso8601_opt
                     |> Option.map (fun ts ->
                            ( ts
                            , keeper_name
                            , Json_util.get_int receipt "turn_count" )))
            in
            let runtime_refs =
              direct_runtime_trusts
              |> List.filter_map (fun (keeper_name, trust) ->
                     Option.bind (trust_latest_event trust) (fun ev ->
                         Json_util.get_float ev "ts_unix")
                     |> Option.map (fun ts ->
                            (ts, keeper_name, Json_util.get_int trust "turn_id")))
            in
            let latest_keeper_ref, latest_turn_ref =
              match
                receipt_refs @ runtime_refs
                |> List.sort (fun (l, _, _) (r, _, _) -> Float.compare r l)
              with
              | [] -> (None, None)
              | (top_ts, top_keeper, top_turn) :: more ->
                  let winners =
                    (top_keeper, top_turn)
                    :: (more
                        |> List.filter_map (fun (ts, k, turn) ->
                               if Float.equal ts top_ts then Some (k, turn)
                               else None))
                    |> List.sort_uniq (fun (lk, lt) (rk, rt) ->
                           let cmp = String.compare lk rk in
                           if cmp <> 0 then cmp
                           else Option.compare Int.compare lt rt)
                  in
                  (match winners with
                   | [ (k, turn) ] -> (Some k, turn)
                   | [] | _ :: _ :: _ -> (None, None))
            in
            Activity_observed
              {
                source;
                last_activity_at = raw;
                stagnation_seconds;
                latest_keeper_ref;
                latest_turn_ref;
              }
      in
      Ok lookup

let make_live_ctx ~(config : Workspace_utils.config) ~caller ?read_cache_stats
    ?keeper_costs ?runtime_probe ?tool_series ?models_metrics ?reads_keeper
    ?board_reader ?authz_state
    ?(observer_instance_id = Build_identity.runtime_instance_id) () =
  let tasks_cache = ref None in
  let load_tasks () =
    memoize "tasks" tasks_cache (fun () -> load_tasks_uncached config)
  in
  let pending_approvals_lookup =
    lazy
      (Keeper_approval_queue.list_pending_dashboard_json_for_workspace
         ~base_path:config.base_path)
  in
  let goal_links_lookup =
    lazy (project_goal_links config pending_approvals_lookup load_tasks)
  in
  let goal_activity_lookup =
    lazy (project_goal_activity config goal_links_lookup)
  in
  Live
    {
      workspace_config = config;
      candle_request = Graphql_candle.create_request config;
      caller;
      read_cache_stats;
      keeper_costs;
      runtime_probe;
      tool_series;
      models_metrics;
      reads_keeper;
      board_reader;
      authz_state;
      observer_instance_id;
      sandbox_request = Graphql_sandboxes.create_request ~base_path:config.base_path;
      criterion_review_lookup =
        lazy
          (project_criterion_review
             (Domain_pool_ref.submit_io_or_inline
                ~name:"Graphql_api.load_criterion_review" (fun () ->
                  Goal_criterion_review.load config)));
      verification_lookup = lazy (project_verification config);
      pending_approvals_lookup;
      runtime_tools_usage_request = lazy (Graphql_runtime_tools_usage.create_request config);
      lane_addons_request = Graphql_lane_addons.create_request config;
      goal_links_lookup;
      goal_activity_lookup;
      measurement_lookup =
        lazy
          (Domain_pool_ref.submit_io_or_inline
             ~name:"Graphql_api.load_goal_measurement" (fun () ->
               Goal_measurement.load config));
      goals_cache = ref None;
      tasks_cache;
      task_goal_map_cache = ref None;
      verification_rocq_cache = ref None;
      verification_runs_cache = ref None;
      goal_verification_runs_cache = ref None;
      lane_runs_cache = ref None;
      keeper_groups_cache = ref None;
      entity_edge_resolutions = ref 0;
      response_cache_stamps = ref [];
      response_cache_taint = ref false;
    }

let max_entity_edge_resolutions = 2000

let consume_entity_edge_budget (live : live_ctx) (count : int) :
    (unit, Gql_field_error.t) result =
  let charge = max 1 count in
  let next = !(live.entity_edge_resolutions) + charge in
  if next > max_entity_edge_resolutions then
    Error
      (Gql_field_error.Failed
         (Printf.sprintf
            "GraphQL entity edge resolution limit exceeded (max %d per request)"
            max_entity_edge_resolutions))
  else (
    live.entity_edge_resolutions := next;
    Ok ())

let load_goals_memoized (live : live_ctx) :
    (memoized_goals, Goal_store.unavailable) result =
  memoize "goals" live.goals_cache (fun () ->
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Result.map
            (fun mg_goals ->
              let mg_by_id =
                List.fold_left
                  (fun acc (g : Goal_store.goal) -> StringMap.add g.id g acc)
                  StringMap.empty mg_goals
              in
              { mg_goals; mg_by_id })
            (Goal_store.list_goals_result live.workspace_config ())))

let load_tasks_memoized (live : live_ctx) : (memoized_tasks, string) result =
  memoize "tasks" live.tasks_cache (fun () ->
      load_tasks_uncached live.workspace_config)

let load_task_goal_map_memoized (live : live_ctx) :
    (string list Workspace_goal_index.Task_id_map.t, string) result =
  memoize "task_goal_map" live.task_goal_map_cache (fun () ->
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Result.map
            (fun goal_task_links ->
              Workspace_goal_index.build_task_goal_map ~goal_task_links ())
            (Workspace_goal_index.read_goal_task_links_r live.workspace_config)))

let load_verification_runs_memoized (live : live_ctx) :
    memoized_verification_runs =
  memoize "verification_runs" live.verification_runs_cache (fun () ->
      let mvr_runs =
        Verification_run_registry.list_runs
          (Verification_run_registry.global ())
      in
      let mvr_by_id =
        List.fold_left
          (fun acc (r : Verification_run_registry.run) ->
            StringMap.add r.verification_id r acc)
          StringMap.empty mvr_runs
      in
      { mvr_runs; mvr_by_id })

(* One in-memory read of the registry per request. [Goal_verification_run_registry.get]
   would fold the whole JSONL file for every id; this registry keeps each row
   whole in memory, so the listed row is the row [get] would return. *)
let load_goal_verification_runs_memoized (live : live_ctx) :
    memoized_goal_verification_runs =
  memoize "goal_verification_runs" live.goal_verification_runs_cache (fun () ->
      let mgvr_rows =
        Goal_verification_run_registry.list_runs
          (Goal_verification_run_registry.global ())
      in
      let mgvr_reviews_by_id =
        List.fold_left
          (fun acc -> function
            | Goal_verification_run_registry.Review run ->
                StringMap.add run.run_id run acc
            | Goal_verification_run_registry.Scan_skipped _ -> acc)
          StringMap.empty mgvr_rows
      in
      { mgvr_rows; mgvr_reviews_by_id })

(* The review run a verdict or a global id names, while the registry still
   holds it. A skipped scan is not a review run, so its id finds nothing. *)
let retained_review_run (live : live_ctx) ~run_id =
  StringMap.find_opt run_id
    (load_goal_verification_runs_memoized live).mgvr_reviews_by_id

let load_keeper_groups_memoized (live : live_ctx) : memoized_keeper_groups =
  memoize "keeper_groups" live.keeper_groups_cache (fun () ->
      let mkg_snapshot =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            load_keeper_groups_snapshot live.workspace_config)
      in
      let mkg_named, mkg_ungrouped, mkg_by_keeper =
        List.fold_left
          (fun (named, ungrouped, by_keeper) (g : keeper_group_row) ->
            let named, ungrouped =
              match g.group_name with
              | Some name -> (StringMap.add name g named, ungrouped)
              | None -> (named, Some g)
            in
            let by_keeper =
              List.fold_left
                (fun acc keeper_name -> StringMap.add keeper_name g acc)
                by_keeper g.keepers
            in
            (named, ungrouped, by_keeper))
          (StringMap.empty, None, StringMap.empty) mkg_snapshot.groups
      in
      { mkg_snapshot; mkg_named; mkg_ungrouped; mkg_by_keeper })

let ordered_seconds start finish =
  match start, finish with
  | Some first, Some last when first <= last -> Some (last -. first)
  | _ -> None

let timing_for_proven ~(goal : Goal_store.goal)
    (verdict : Goal_verification.verdict) =
  match verdict.outcome with
  | Goal_verification.Refuted _ -> None
  | Goal_verification.Proven ->
      (match goal.phase with
       | Goal_phase.Awaiting_confirmation ->
           let created = Masc_domain.parse_iso8601_opt goal.created_at in
           let proven = Masc_domain.parse_iso8601_opt verdict.recorded_at in
           let proven_at =
             match created, proven with
             | Some first, Some proof when proof < first -> None
             | None, Some _ | Some _, Some _ -> Some verdict.recorded_at
             | None, None | Some _, None -> None
           in
           Some
             (Timing_awaiting_operator
                {
                  creation_to_proof_seconds = ordered_seconds created proven;
                  proven_at;
                })
       | Goal_phase.Executing
       | Goal_phase.Verifying
       | Goal_phase.Completed
       | Goal_phase.Dropped
       | Goal_phase.Paused _
       | Goal_phase.Blocked _ -> None)

let timing_for_confirmed ~(goal : Goal_store.goal)
    (verdict : Goal_verification.verdict)
    (confirmation : Goal_verification.confirmation) =
  match verdict.outcome with
  | Goal_verification.Refuted _ -> None
  | Goal_verification.Proven ->
      (match goal.phase with
       | Goal_phase.Completed ->
           let times =
             Goal_verification.confirmed_intervals ~goal verdict confirmation
           in
           Some
             (Timing_confirmed
                {
                  creation_to_proof_seconds = times.creation_to_proof_seconds;
                  proof_to_confirmation_seconds =
                    times.proof_to_confirmation_seconds;
                })
       | Goal_phase.Executing
       | Goal_phase.Verifying
       | Goal_phase.Awaiting_confirmation
       | Goal_phase.Dropped
       | Goal_phase.Paused _
       | Goal_phase.Blocked _ -> None)

let authorize_caller (caller : Auth_gate.authenticated) (gate : field_gate) :
    (unit, Gql_field_error.t) result =
  let admitted =
    match gate with
    | Holds perm -> Auth_gate.holds caller perm
    | Owns_provider -> Auth_gate.owns_provider caller
    | Owns_keeper -> Auth_gate.owns_keeper caller
  in
  match admitted with
  | Ok _ -> Ok ()
  | Error reason ->
      Error (Gql_field_error.Forbidden (Auth_gate.reason_to_string reason))

let authorize_caller_entry (caller : Auth_gate.authenticated) ~parent ~field :
    (unit, Gql_field_error.t) result =
  match
    List.find_opt
      (fun (p, f, _) -> String.equal p parent && String.equal f field)
      field_permissions
  with
  | None ->
      Error
        (Gql_field_error.Failed
           (Printf.sprintf "Missing permission declaration for %s.%s" parent
              field))
  | Some (_, _, gate) -> authorize_caller caller gate

let authorize_entry (ctx : ctx) ~parent ~field =
  match ctx with
  | Introspection_only ->
      Error (Gql_field_error.Failed "introspection-only context")
  | Live live ->
      Result.map (fun () -> live)
        (authorize_caller_entry live.caller ~parent ~field)

let require_live = function
  | Introspection_only -> failwith "unreachable in introspection context"
  | Live live -> live

(* ------------------------------------------------------------------------- *)
(* GraphQL schema types. Every add_type registration runs once: at top       *)
(* level, or inside the entity graph's [Schema.fix] closure, which runs once.*)
(* ------------------------------------------------------------------------- *)

let node_typ : (ctx, [ `Node ]) Schema.abstract_typ =
  Schema.interface "Node" ~fields:(fun _ ->
      [ Schema.abstract_field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
      ])

let goal_phase_kind_typ =
  Schema.enum "GoalPhaseKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (goal_phase_kind_name v) ~value:v)
         Goal_phase.Kind.all)

let goal_resumable_phase_typ =
  Schema.enum "GoalResumablePhase"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (graphql_resumable_phase_name v) ~value:v)
         all_of_graphql_resumable_phase)

let goal_phase_typ =
  Schema.obj "GoalPhase"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null goal_phase_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Goal_phase.t) -> Goal_phase.kind p)
      ; Schema.field "resumePhase"
          ~typ:goal_resumable_phase_typ
          ~args:Arg.[]
          ~resolve:(fun _ (p : Goal_phase.t) ->
            match p with
            | Goal_phase.Paused r | Goal_phase.Blocked r ->
                Some (graphql_resumable_phase_of r)
            | Goal_phase.Executing | Goal_phase.Verifying
            | Goal_phase.Awaiting_confirmation | Goal_phase.Completed
            | Goal_phase.Dropped ->
                None)
      ]

let goal_measure_direction_typ =
  Schema.enum "GoalMeasureDirection"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (graphql_measure_direction_name v) ~value:v)
         all_of_graphql_measure_direction)

let goal_count_measure_typ =
  Schema.obj "GoalCountMeasure"
    ~fields:
      [ Schema.field "noun"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (noun, _total) -> noun)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_noun, total) -> total)
      ]

let goal_quantity_measure_typ =
  Schema.obj "GoalQuantityMeasure"
    ~fields:
      [ Schema.field "unit"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (unit_, _dir, _target) -> unit_)
      ; Schema.field "direction"
          ~typ:(Schema.non_null goal_measure_direction_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_unit, dir, _target) ->
            graphql_measure_direction_of dir)
      ; Schema.field "target"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (_unit, _dir, target) -> target)
      ]

let goal_done_when_measure_typ =
  Schema.obj "GoalDoneWhenMeasure"
    ~fields:
      [ Schema.field "condition"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ condition -> condition)
      ]

let goal_measure_typ : (ctx, [ `GoalMeasure ]) Schema.abstract_typ =
  Schema.union "GoalMeasure"

let measure_as_count = Schema.add_type goal_measure_typ goal_count_measure_typ

let measure_as_quantity =
  Schema.add_type goal_measure_typ goal_quantity_measure_typ

let measure_as_done_when =
  Schema.add_type goal_measure_typ goal_done_when_measure_typ

let wrap_goal_measure (m : Goal_measure.t) =
  match m with
  | Goal_measure.Count { noun; total } ->
      measure_as_count ((noun :> string), (total :> int))
  | Goal_measure.Quantity { unit; direction; target } ->
      measure_as_quantity ((unit :> string), direction, (target :> float))
  | Goal_measure.Done_when { condition } ->
      measure_as_done_when (condition :> string)

let goal_criterion_typ =
  Schema.obj "GoalCriterion"
    ~fields:
      [ Schema.field "revision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (Goal_store.Criterion { revision; _ }) -> revision)
      ; Schema.field "title"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (Goal_store.Criterion { title; _ }) -> title)
      ; Schema.field "measure"
          ~typ:(Schema.non_null goal_measure_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (Goal_store.Criterion { measure; _ }) ->
            wrap_goal_measure measure)
      ; Schema.field "procedure"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (Goal_store.Criterion { procedure; _ }) -> procedure)
      ]

let goal_criterion_review_typ :
    (ctx, [ `GoalCriterionReview ]) Schema.abstract_typ =
  Schema.union "GoalCriterionReview"


let goal_criterion_review_unavailable_typ =
  Schema.obj "GoalCriterionReviewUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> Some detail)
      ]

let goal_criterion_review_unavailable_as_review =
  Schema.add_type goal_criterion_review_typ
    goal_criterion_review_unavailable_typ


let goal_criterion_review_unchecked_typ =
  Schema.obj "GoalCriterionReviewUnchecked"
    ~fields:
      [ Schema.field "unchecked"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_criterion_review_unchecked_as_review =
  Schema.add_type goal_criterion_review_typ
    goal_criterion_review_unchecked_typ


let goal_criterion_review_deferred_typ =
  Schema.obj "GoalCriterionReviewDeferred"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            r.criterion_revision)

      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.text)

      ]

let goal_criterion_review_deferred_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_deferred_typ


let goal_criterion_review_dispatching_typ =
  Schema.obj "GoalCriterionReviewDispatching"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            r.criterion_revision)

      ; Schema.field "dispatching"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (_r : criterion_review_payload) -> true)

      ]

let goal_criterion_review_dispatching_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_dispatching_typ


let goal_criterion_review_executionunknown_typ =
  Schema.obj "GoalCriterionReviewExecutionUnknown"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            r.criterion_revision)

      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.text)

      ]

let goal_criterion_review_executionunknown_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_executionunknown_typ


let goal_criterion_review_judgmentpending_typ =
  Schema.obj "GoalCriterionReviewJudgmentPending"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            r.criterion_revision)

      ; Schema.field "judgmentPending"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (_r : criterion_review_payload) -> true)

      ]

let goal_criterion_review_judgmentpending_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_judgmentpending_typ


let goal_criterion_review_needsrevision_typ =
  Schema.obj "GoalCriterionReviewNeedsRevision"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            r.criterion_revision)

      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            match r.text with
            | Some text -> text
            | None -> failwith "criterion review text missing for GoalCriterionReviewNeedsRevision")

      ]

let goal_criterion_review_needsrevision_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_needsrevision_typ


let goal_criterion_review_pending_typ =
  Schema.obj "GoalCriterionReviewPending"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            r.criterion_revision)

      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.text)

      ]

let goal_criterion_review_pending_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_pending_typ


let goal_criterion_review_superseded_typ =
  Schema.obj "GoalCriterionReviewSuperseded"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            r.criterion_revision)

      ; Schema.field "superseded"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (_r : criterion_review_payload) -> true)

      ]

let goal_criterion_review_superseded_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_superseded_typ


let goal_criterion_review_viable_typ =
  Schema.obj "GoalCriterionReviewViable"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) -> r.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            r.criterion_revision)

      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : criterion_review_payload) ->
            match r.text with
            | Some text -> text
            | None -> failwith "criterion review text missing for GoalCriterionReviewViable")

      ]

let goal_criterion_review_viable_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_viable_typ


let criterion_review_as_goal_criterion_review = function
  | Criterion_review_unavailable detail ->
      goal_criterion_review_unavailable_as_review detail
  | Criterion_review_unchecked ->
      goal_criterion_review_unchecked_as_review ()
  | Criterion_review_pending r ->
      goal_criterion_review_pending_as_review r
  | Criterion_review_dispatching r ->
      goal_criterion_review_dispatching_as_review r
  | Criterion_review_execution_unknown r ->
      goal_criterion_review_executionunknown_as_review r
  | Criterion_review_judgment_pending r ->
      goal_criterion_review_judgmentpending_as_review r
  | Criterion_review_deferred r ->
      goal_criterion_review_deferred_as_review r
  | Criterion_review_superseded r ->
      goal_criterion_review_superseded_as_review r
  | Criterion_review_viable r -> goal_criterion_review_viable_as_review r
  | Criterion_review_needs_revision r ->
      goal_criterion_review_needsrevision_as_review r

let completion_authority_kind_typ =
  Schema.enum "CompletionAuthorityKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (authority_kind_name v) ~value:v)
         all_of_authority_kind)

let harness_evaluation_gate_typ =
  Schema.enum "HarnessEvaluationGate"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (harness_evaluation_gate_name v) ~value:v)
         all_of_harness_evaluation_gate)

let goal_confirmation_timing_typ :
    (ctx, [ `GoalConfirmationTiming ]) Schema.abstract_typ =
  Schema.union "GoalConfirmationTiming"

let goal_confirmation_awaiting_timing_typ =
  Schema.obj "GoalConfirmationAwaitingTiming"
    ~fields:
      [ Schema.field "creationToProofSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (t : awaiting_timing_view) ->
            t.creation_to_proof_seconds)
      ; Schema.field "provenAt"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (t : awaiting_timing_view) -> t.proven_at)
      ]

let goal_confirmation_awaiting_timing_as_timing =
  Schema.add_type goal_confirmation_timing_typ
    goal_confirmation_awaiting_timing_typ

let goal_confirmation_completed_timing_typ =
  Schema.obj "GoalConfirmationCompletedTiming"
    ~fields:
      [ Schema.field "creationToProofSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (t : confirmed_timing_view) ->
            t.creation_to_proof_seconds)
      ; Schema.field "proofToConfirmationSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (t : confirmed_timing_view) ->
            t.proof_to_confirmation_seconds)
      ]

let goal_confirmation_completed_timing_as_timing =
  Schema.add_type goal_confirmation_timing_typ
    goal_confirmation_completed_timing_typ

let timing_as_goal_confirmation_timing = function
  | Timing_awaiting_operator t ->
      goal_confirmation_awaiting_timing_as_timing t
  | Timing_confirmed t -> goal_confirmation_completed_timing_as_timing t

let goal_completion_idle_typ =
  Schema.obj "GoalCompletionIdle"
    ~fields:
      [ Schema.field "idle"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_proof_pending_typ =
  Schema.obj "GoalProofPending"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : proof_pending_view) -> p.request_id)
      ; Schema.field "requestedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : proof_pending_view) -> p.requested_at)
      ; Schema.field "criterion"
          ~typ:(Schema.non_null goal_criterion_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : proof_pending_view) -> p.criterion)
      ]

let goal_historical_completion_typ :
    (ctx, [ `GoalHistoricalCompletion ]) Schema.abstract_typ =
  Schema.union "GoalHistoricalCompletion"

let hist_as_pending =
  Schema.add_type goal_historical_completion_typ goal_proof_pending_typ

let goal_completion_state_typ :
    (ctx, [ `GoalCompletionState ]) Schema.abstract_typ =
  Schema.union "GoalCompletionState"

let comp_as_idle =
  Schema.add_type goal_completion_state_typ goal_completion_idle_typ

let comp_as_pending =
  Schema.add_type goal_completion_state_typ goal_proof_pending_typ

let goal_verification_ledger_error_typ =
  Schema.obj "GoalVerificationLedgerError"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ detail -> detail)
      ]

let goal_verification_result_typ :
    (ctx, [ `GoalVerificationResult ]) Schema.abstract_typ =
  Schema.union "GoalVerificationResult"

let goal_linked_task_summary_typ =
  Schema.obj "GoalLinkedTaskSummary"
    ~fields:
      [ Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_linked_task_summary_view) -> s.total)
      ; Schema.field "done"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_linked_task_summary_view) -> s.done_count)
      ; Schema.field "open"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_linked_task_summary_view) -> s.open_count)
      ; Schema.field "terminal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_linked_task_summary_view) -> s.terminal)
      ; Schema.field "awaitingVerification"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_linked_task_summary_view) ->
            s.awaiting_verification)
      ; Schema.field "cancelled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_linked_task_summary_view) -> s.cancelled)
      ; Schema.field "unassigned"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_linked_task_summary_view) -> s.unassigned)
      ]

let goal_activity_source_typ =
  Schema.enum "GoalActivitySource"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (goal_activity_source_name v) ~value:v)
         all_of_goal_activity_source)

let goal_activity_observed_typ =
  Schema.obj "GoalActivityObserved"
    ~fields:
      [ Schema.field "source"
          ~typ:(Schema.non_null goal_activity_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) -> a.source)
      ; Schema.field "lastActivityAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) ->
            a.last_activity_at)
      ; Schema.field "stagnationSeconds"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) ->
            a.stagnation_seconds)
      ; Schema.field "latestKeeperRef"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) ->
            a.latest_keeper_ref)
      ; Schema.field "latestTurnRef"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) ->
            a.latest_turn_ref)
      ]

let goal_activity_unavailable_typ =
  Schema.obj "GoalActivityUnavailable"
    ~fields:
      [ Schema.field "unavailable"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ _detail -> true)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ detail -> detail)
      ]

let goal_activity_typ : (ctx, [ `GoalActivity ]) Schema.abstract_typ =
  Schema.union "GoalActivity"

let activity_as_observed =
  Schema.add_type goal_activity_typ goal_activity_observed_typ

let activity_as_unavailable =
  Schema.add_type goal_activity_typ goal_activity_unavailable_typ

(* ------------------------------------------------------------------------- *)
(* Goal measurement and the evidence reference it names                      *)
(* ------------------------------------------------------------------------- *)

(* [evt_target] is the reference without its prefix: the artifact path, the
   note text, or the board post, fusion run, or task id. *)
type evidence_reference_target = {
  evt_reference : string;
  evt_target : string;
}

type evidence_reference_form =
  | Evidence_artifact of evidence_reference_target
  | Evidence_note of evidence_reference_target
  | Evidence_board_post of evidence_reference_target
  | Evidence_fusion_run of evidence_reference_target
  | Evidence_task of evidence_reference_target
  | Evidence_unresolvable of evidence_reference_target

(* The only place an evidence reference becomes a GraphQL union member, so no
   client reads a prefix. The grammar belongs to the verification store. The
   measurement store refuses, on record and on load, a reference the store
   cannot resolve and an artifact path its snapshotter refuses
   ([Goal_measurement.evidence_reference]). A row that still names one is
   read as a measurement that cannot be read, with this reason. *)
let classify_evidence_reference reference =
  let target evt_target = { evt_reference = reference; evt_target } in
  let unresolvable () =
    Error
      (Printf.sprintf "measurement evidence %S is not one of %s" reference
         (String.concat ", "
            Workspace_verification_store.resolvable_reference_forms))
  in
  match Workspace_verification_store.classify_evidence_reference reference with
  | Workspace_verification_store.Artifact_reference path ->
      if Workspace_verification_store.valid_producer_relative_path path then
        Ok (Evidence_artifact (target path))
      else unresolvable ()
  | Workspace_verification_store.Note_reference text ->
      Ok (Evidence_note (target text))
  | Workspace_verification_store.Collaboration_reference
      (Workspace_verification_store.Board_source, post_id) ->
      Ok (Evidence_board_post (target post_id))
  | Workspace_verification_store.Collaboration_reference
      (Workspace_verification_store.Fusion_source, run_id) ->
      Ok (Evidence_fusion_run (target run_id))
  | Workspace_verification_store.Collaboration_reference
      (Workspace_verification_store.Task_source, task_id) ->
      Ok (Evidence_task (target task_id))
  | Workspace_verification_store.Check_reference _
  | Workspace_verification_store.Unresolvable_reference -> unresolvable ()

let evidence_reference_typ : (ctx, [ `EvidenceReference ]) Schema.abstract_typ =
  Schema.union "EvidenceReference"

let evidence_reference_target_typ name ~target_field =
  Schema.obj name
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : evidence_reference_target) -> e.evt_reference)
      ; Schema.field target_field
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : evidence_reference_target) -> e.evt_target)
      ]

let evidence_as_artifact =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceArtifact" ~target_field:"path")

let evidence_as_note =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceNote" ~target_field:"text")

let evidence_as_board_post =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceBoardPost" ~target_field:"postId")

let evidence_as_fusion_run =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceFusionRun" ~target_field:"runId")

(* The Task is named by id only. A [Task] edge here would fail the whole
   answer when the Task store cannot be read. *)
let evidence_as_task =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceTask" ~target_field:"taskId")

let evidence_as_unresolvable =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceUnresolvable" ~target_field:"text")

let wrap_evidence_reference = function
  | Evidence_artifact target -> evidence_as_artifact target
  | Evidence_note target -> evidence_as_note target
  | Evidence_board_post target -> evidence_as_board_post target
  | Evidence_fusion_run target -> evidence_as_fusion_run target
  | Evidence_task target -> evidence_as_task target
  | Evidence_unresolvable target -> evidence_as_unresolvable target

(* A verdict's submitted evidence is free-form: classify it when it resolves,
   and keep the raw string as an unresolvable member when it does not. The
   measurement path keeps the refusing classify above. *)
let evidence_reference_or_unresolvable reference =
  match classify_evidence_reference reference with
  | Ok form -> form
  | Error _ ->
      Evidence_unresolvable
        { evt_reference = reference; evt_target = reference }

let goal_measurement_typ : (ctx, [ `GoalMeasurement ]) Schema.abstract_typ =
  Schema.union "GoalMeasurement"

let verification_run_unavailable_reason_typ =
  Schema.enum "VerificationRunUnavailableReason"
    ~values:
      (List.map
         (fun v ->
            Schema.enum_value (verification_run_unavailable_reason_name v) ~value:v)
         all_of_verification_run_unavailable_reason)

let verification_run_unavailable_typ =
  Schema.obj "VerificationRunUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null verification_run_unavailable_reason_typ)
          ~args:Arg.[]
          ~resolve:(fun _ reason -> reason)
      ]

let verification_run_result_typ :
    (ctx, [ `VerificationRunResult ]) Schema.abstract_typ =
  Schema.union "VerificationRunResult"

let verification_run_unavailable_as_result =
  Schema.add_type verification_run_result_typ verification_run_unavailable_typ

let goal_verification_review_run_unavailable_typ =
  Schema.obj "GoalVerificationReviewRunUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null verification_run_unavailable_reason_typ)
          ~args:Arg.[]
          ~resolve:(fun _ reason -> reason)
      ]

let goal_verification_review_run_result_typ :
    (ctx, [ `GoalVerificationReviewRunResult ]) Schema.abstract_typ =
  Schema.union "GoalVerificationReviewRunResult"

let goal_verification_review_run_unavailable_as_result =
  Schema.add_type goal_verification_review_run_result_typ
    goal_verification_review_run_unavailable_typ

type reported_measurement = {
  rm_measurement : Goal_measurement.t;
  rm_evidence : evidence_reference_form;
}

let measurement_as_reported =
  Schema.add_type goal_measurement_typ
    (Schema.obj "GoalMeasurementReported"
       ~fields:
         [ Schema.field "measurementId"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) -> r.rm_measurement.id)
         ; Schema.field "criterionRevision"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) ->
               r.rm_measurement.criterion_revision)
         ; Schema.field "observedValue"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) ->
               r.rm_measurement.observed_value)
         ; Schema.field "evidence"
             ~typ:(Schema.non_null evidence_reference_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) ->
               wrap_evidence_reference r.rm_evidence)
         ; Schema.field "actor"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) -> r.rm_measurement.actor)
         ; Schema.field "recordedAt"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) ->
               r.rm_measurement.recorded_at)
         ])

(* No measurement is recorded against the Goal's current criterion revision.
   A measurement of an earlier revision reads this way too. *)
let measurement_as_not_recorded =
  Schema.add_type goal_measurement_typ
    (Schema.obj "GoalMeasurementNotRecorded"
       ~fields:
         [ Schema.field "criterionRevision"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (criterion_revision : string) ->
               criterion_revision)
         ])

let goal_measurement_unavailable_reason_typ =
  Schema.enum "GoalMeasurementUnavailableReason"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (goal_measurement_unavailable_reason_name v)
             ~value:v)
         all_of_goal_measurement_unavailable_reason)

let measurement_as_unavailable =
  Schema.add_type goal_measurement_typ
    (Schema.obj "GoalMeasurementUnavailable"
       ~fields:
         [ Schema.field "reason"
             ~typ:(Schema.non_null goal_measurement_unavailable_reason_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (u : goal_measurement_unavailable_view) ->
               u.reason)
         ; Schema.field "detail"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (u : goal_measurement_unavailable_view) ->
               u.detail)
         ])

(* The latest measurement under the Goal's current criterion revision. *)
let goal_measurement_of lookup (g : Goal_store.goal) =
  match Goal_measurement.latest_for_goal lookup g with
  | Error detail ->
      measurement_as_unavailable
        { reason = Gmur_source_unavailable; detail }
  | Ok None -> measurement_as_not_recorded g.criterion_revision
  | Ok (Some measurement) -> (
      match classify_evidence_reference measurement.Goal_measurement.evidence with
      | Ok evidence ->
          measurement_as_reported
            { rm_measurement = measurement; rm_evidence = evidence }
      | Error detail ->
          measurement_as_unavailable
            { reason = Gmur_evidence_unresolvable; detail })

(* ------------------------------------------------------------------------- *)
(* Published artifact checks: who confirmed which report revision            *)
(* ------------------------------------------------------------------------- *)

let artifact_check_state_name = function
  | Published_artifact_check.Checked -> "CHECKED"
  | Published_artifact_check.Unchecked -> "UNCHECKED"

let artifact_check_state_typ =
  Schema.enum "ArtifactCheckState"
    ~doc:
      "Unchecking persists a new record with a new change id, so a check is \
       never deleted."
    ~values:
      (List.map
         (fun v -> Schema.enum_value (artifact_check_state_name v) ~value:v)
         [ Published_artifact_check.Checked; Published_artifact_check.Unchecked ])

let artifact_check_typ =
  Schema.obj "ArtifactCheck"
    ~doc:
      "One workspace-wide human confirmation of one immutable report \
       revision."
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.target.Published_artifact_check.id)
      ; Schema.field "revision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.target.Published_artifact_check.revision)
      ; Schema.field "bodySha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.target
              .Published_artifact_check.body_sha256)
      ; Schema.field "state"
          ~typ:(Schema.non_null artifact_check_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.state)
      ; Schema.field "changeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.change_id)
      ; Schema.field "changedBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.changed_by)
      ; Schema.field "changedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.changed_at)
      ]

let artifact_check_diagnostic_typ =
  Schema.obj "ArtifactCheckDiagnostic"
    ~doc:"A check record file the listing could not read, and why."
    ~fields:
      [ Schema.field "file"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((file, _error) : string * string) -> file)
      ; Schema.field "error"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_file, error) : string * string) -> error)
      ]

let artifact_checks_result_typ :
    (ctx, [ `ArtifactChecksResult ]) Schema.abstract_typ =
  Schema.union "ArtifactChecksResult"

let artifact_checks_as_listing =
  Schema.add_type artifact_checks_result_typ
    (Schema.obj "ArtifactChecksListing"
       ~doc:
         "Every check record. A listing with no diagnostics is authoritative \
          for a missing record; with diagnostics it is partial."
       ~fields:
         [ Schema.field "checks"
             ~typ:
               (Schema.non_null
                  (Schema.list (Schema.non_null artifact_check_typ)))
             ~args:Arg.[]
             ~resolve:(fun _ (l : Published_artifact_check_store.listing) ->
               l.Published_artifact_check_store.checks)
         ; Schema.field "diagnostics"
             ~typ:
               (Schema.non_null
                  (Schema.list (Schema.non_null artifact_check_diagnostic_typ)))
             ~args:Arg.[]
             ~resolve:(fun _ (l : Published_artifact_check_store.listing) ->
               l.Published_artifact_check_store.diagnostics)
         ])

let artifact_checks_as_unavailable =
  Schema.add_type artifact_checks_result_typ
    (Schema.obj "ArtifactChecksUnavailable"
       ~doc:"The check store could not be listed."
       ~fields:
         [ Schema.field "detail"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (detail : string) -> detail)
         ])

(* ------------------------------------------------------------------------- *)
(* Relay Cursor Connections (https://relay.dev/graphql/connections.htm)      *)
(* ------------------------------------------------------------------------- *)

let page_info_typ : (ctx, Graphql_relay_connection.page_info option) Schema.typ
    =
  Schema.obj "PageInfo"
    ~fields:
      [ Schema.field "hasNextPage"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Graphql_relay_connection.page_info) ->
            p.has_next_page)
      ; Schema.field "hasPreviousPage"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Graphql_relay_connection.page_info) ->
            p.has_previous_page)
      ; Schema.field "startCursor"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Graphql_relay_connection.page_info) ->
            p.start_cursor)
      ; Schema.field "endCursor"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Graphql_relay_connection.page_info) ->
            p.end_cursor)
      ]

let encode_float_bits_hex (value : float) : string =
  let normalized = if value = 0.0 then 0.0 else value in
  Printf.sprintf "%016Lx" (Int64.bits_of_float normalized)

let is_lower_hex_char = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false

let decode_float_bits_hex (hex : string) : (float, string) result =
  if String.length hex <> 16 || not (String.for_all is_lower_hex_char hex) then
    Error "Invalid float cursor timestamp"
  else
    match Int64.of_string_opt ("0x" ^ hex) with
    | None -> Error "Invalid float cursor timestamp"
    | Some bits ->
        let value = Int64.float_of_bits bits in
        if not (Float.is_finite value) then
          Error "Non-finite float cursor timestamp"
        else if value = 0.0 && not (String.equal hex "0000000000000000") then
          Error "Non-canonical negative zero cursor timestamp"
        else Ok value

let make_timed_id_key_codec ~prefix :
    (float * string) Graphql_relay_connection.key_codec =
  {
    prefix;
    encode_key =
      (fun (started_at, id) -> encode_float_bits_hex started_at ^ ":" ^ id);
    decode_key =
      (fun raw ->
        match String.index_opt raw ':' with
        | None -> Error (Printf.sprintf "Missing %s cursor separator" prefix)
        | Some sep ->
            let hex = String.sub raw 0 sep in
            let id = String.sub raw (sep + 1) (String.length raw - sep - 1) in
            if String.length id = 0 then
              Error (Printf.sprintf "Empty %s cursor id" prefix)
            else
              (match decode_float_bits_hex hex with
               | Error _ as err -> err
               | Ok started_at -> Ok (started_at, id)));
    equal_key =
      (fun (t1, id1) (t2, id2) ->
        Float.compare t1 t2 = 0 && String.equal id1 id2);
    compare_key =
      (fun (t1, id1) (t2, id2) ->
        match Float.compare t2 t1 with
        | 0 -> String.compare id2 id1
        | order -> order);
  }

let map_connection_nodes (f : 'a -> 'b)
    (conn : 'a Graphql_relay_connection.connection) :
    'b Graphql_relay_connection.connection =
  {
    conn with
    edges =
      List.map
        (fun (e : 'a Graphql_relay_connection.edge) ->
          { Graphql_relay_connection.node = f e.node; cursor = e.cursor })
        conn.edges;
  }

let make_connection_typ ~prefix ?total_count_doc
    (node_typ : (ctx, 'a option) Schema.typ) :
    (ctx, 'a Graphql_relay_connection.connection option) Schema.typ =
  let edge_typ : (ctx, 'a Graphql_relay_connection.edge option) Schema.typ =
    Schema.obj (prefix ^ "Edge")
      ~fields:
        [ Schema.field "cursor"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : 'a Graphql_relay_connection.edge) -> e.cursor)
        ; Schema.field "node"
            ~typ:(Schema.non_null node_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : 'a Graphql_relay_connection.edge) -> e.node)
        ]
  in
  Schema.obj (prefix ^ "Connection")
    ~fields:
      [ Schema.field "edges"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null edge_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : 'a Graphql_relay_connection.connection) ->
            c.edges)
      ; Schema.field "pageInfo"
          ~typ:(Schema.non_null page_info_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : 'a Graphql_relay_connection.connection) ->
            c.page_info)
      ; Schema.field "totalCount" ?doc:total_count_doc
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : 'a Graphql_relay_connection.connection) ->
            c.total_count)
      ]

let keyset_connection_field ~doc ~name ~codec ~key_of ~map_node
    ~(conn_typ : (ctx, 'b Graphql_relay_connection.connection option) Schema.typ)
    ~(items : 'src -> 'a list) : (ctx, 'src) Schema.field =
  Schema.io_field ~doc name
    ~typ:(Schema.non_null conn_typ)
    ~args:
      Arg.
        [ Arg.arg "first" ~typ:Arg.int
        ; Arg.arg "after" ~typ:Arg.string
        ; Arg.arg "last" ~typ:Arg.int
        ; Arg.arg "before" ~typ:Arg.string
        ]
    ~resolve:(fun _ (src : 'src) first after last before ->
      Graphql_relay_connection.slice_by_key ~codec ~key_of ?first ?after
        ?last ?before (items src)
      |> Result.map (map_connection_nodes map_node)
      |> Result.map_error Gql_field_error.failed)

let task_history_connection_typ =
  Graphql_task_history.connection_typ ~page_info_typ

(* ------------------------------------------------------------------------- *)
(* Verification run & Task leaf types (shared by Schema.fix entity graph)    *)
(* ------------------------------------------------------------------------- *)

type verification_run_completed_view = {
  vr_outcome : Verification_run_registry.outcome;
  vr_evaluator_runtime : string option;
  vr_elapsed_seconds : float;
  vr_tools : Verification_run_registry.tool_observation list;
}

type verification_runs_snapshot = {
  vr_generated_at : string;
  vr_runs : Verification_run_registry.run list;
}

let verification_tool_disposition_typ =
  Schema.enum "VerificationToolDisposition"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (verification_tool_disposition_name v) ~value:v)
         all_of_verification_tool_disposition)

let verification_infrastructure_stage_typ =
  Schema.enum "VerificationInfrastructureStage"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (verification_infrastructure_stage_name v)
             ~value:v)
         all_of_verification_infrastructure_stage)

let verification_tool_observation_typ =
  Schema.obj "VerificationToolObservation"
    ~fields:
      [ Schema.field "toolName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Verification_run_registry.tool_observation) ->
            t.tool_name)
      ; Schema.field "inputJson"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Verification_run_registry.tool_observation) ->
            Yojson.Safe.to_string t.input)
      ; Schema.field "disposition"
          ~typ:(Schema.non_null verification_tool_disposition_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Verification_run_registry.tool_observation) ->
            verification_tool_disposition_of t.disposition)
      ; Schema.field "outputExcerpt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Verification_run_registry.tool_observation) ->
            t.output_excerpt)
      ; Schema.field "outputTruncated"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Verification_run_registry.tool_observation) ->
            t.output_truncated)
      ; Schema.field "durationMs"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Verification_run_registry.tool_observation) ->
            t.duration_ms)
      ; Schema.field "finishedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Verification_run_registry.tool_observation) ->
            t.finished_at)
      ]

let string_field_obj type_name field_name =
  Schema.obj type_name
    ~fields:
      [ Schema.field field_name
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ value -> value)
      ]

let verification_outcome_approved_typ =
  string_field_obj "VerificationOutcomeApproved" "reason"

let verification_outcome_rejected_typ =
  string_field_obj "VerificationOutcomeRejected" "reason"

let verification_outcome_infrastructure_unavailable_typ =
  Schema.obj "VerificationOutcomeInfrastructureUnavailable"
    ~fields:
      [ Schema.field "stage"
          ~typ:(Schema.non_null verification_infrastructure_stage_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (stage, _detail) -> stage)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_stage, detail) -> detail)
      ]

let verification_outcome_not_reviewed_typ =
  Schema.obj "VerificationOutcomeNotReviewed"
    ~fields:
      [ Schema.field "gate"
          ~typ:(Schema.non_null harness_evaluation_gate_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (gate, _detail) -> gate)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_gate, detail) -> detail)
      ]

let verification_outcome_commit_failed_typ =
  string_field_obj "VerificationOutcomeCommitFailed" "detail"

let verification_outcome_execution_pending_typ =
  string_field_obj "VerificationOutcomeExecutionPending" "detail"

let verification_outcome_execution_repair_required_typ =
  string_field_obj "VerificationOutcomeExecutionRepairRequired" "detail"

let verification_outcome_raised_typ =
  string_field_obj "VerificationOutcomeRaised" "detail"

let verification_outcome_review_cancelled_typ =
  string_field_obj "VerificationOutcomeReviewCancelled" "detail"

let verification_outcome_superseded_typ =
  string_field_obj "VerificationOutcomeSuperseded" "authority"

let verification_outcome_typ :
    (ctx, [ `VerificationOutcome ]) Schema.abstract_typ =
  Schema.union "VerificationOutcome"

let vo_as_approved =
  Schema.add_type verification_outcome_typ verification_outcome_approved_typ

let vo_as_commit_failed =
  Schema.add_type verification_outcome_typ verification_outcome_commit_failed_typ

let vo_as_execution_pending =
  Schema.add_type verification_outcome_typ
    verification_outcome_execution_pending_typ

let vo_as_execution_repair_required =
  Schema.add_type verification_outcome_typ
    verification_outcome_execution_repair_required_typ

let vo_as_infrastructure_unavailable =
  Schema.add_type verification_outcome_typ
    verification_outcome_infrastructure_unavailable_typ

let vo_as_not_reviewed =
  Schema.add_type verification_outcome_typ verification_outcome_not_reviewed_typ

let vo_as_raised =
  Schema.add_type verification_outcome_typ verification_outcome_raised_typ

let vo_as_rejected =
  Schema.add_type verification_outcome_typ verification_outcome_rejected_typ

let vo_as_review_cancelled =
  Schema.add_type verification_outcome_typ
    verification_outcome_review_cancelled_typ

let vo_as_superseded =
  Schema.add_type verification_outcome_typ verification_outcome_superseded_typ

let wrap_verification_outcome = function
  | Verification_run_registry.Approved { reason } -> Ok (vo_as_approved reason)
  | Verification_run_registry.Rejected { reason } -> Ok (vo_as_rejected reason)
  | Verification_run_registry.Infrastructure_unavailable { stage; detail } ->
      Ok
        (vo_as_infrastructure_unavailable
           (verification_infrastructure_stage_of stage, detail))
  | Verification_run_registry.Not_reviewed { gate; detail } -> (
      match harness_evaluation_gate_of_stored_string gate with
      | Error detail -> Error (Gql_field_error.Failed detail)
      | Ok gate -> Ok (vo_as_not_reviewed (gate, detail)))
  | Verification_run_registry.Commit_failed { detail } ->
      Ok (vo_as_commit_failed detail)
  | Verification_run_registry.Execution_pending { detail } ->
      Ok (vo_as_execution_pending detail)
  | Verification_run_registry.Execution_repair_required { detail } ->
      Ok (vo_as_execution_repair_required detail)
  | Verification_run_registry.Raised { detail } -> Ok (vo_as_raised detail)
  | Verification_run_registry.Review_cancelled { detail } ->
      Ok (vo_as_review_cancelled detail)
  | Verification_run_registry.Superseded_by { authority } ->
      Ok (vo_as_superseded authority)

let verification_run_running_typ =
  Schema.obj "VerificationRunRunning"
    ~fields:
      [ Schema.field "running"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let verification_run_completed_typ =
  Schema.obj "VerificationRunCompleted"
    ~fields:
      [ Schema.io_field "outcome"
          ~typ:(Schema.non_null verification_outcome_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : verification_run_completed_view) ->
            wrap_verification_outcome c.vr_outcome)
      ; Schema.field "evaluatorRuntime"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (c : verification_run_completed_view) ->
            c.vr_evaluator_runtime)
      ; Schema.field "elapsedSeconds"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (c : verification_run_completed_view) ->
            c.vr_elapsed_seconds)
      ; Schema.field "tools"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null verification_tool_observation_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : verification_run_completed_view) -> c.vr_tools)
      ]

let verification_run_state_typ :
    (ctx, [ `VerificationRunState ]) Schema.abstract_typ =
  Schema.union "VerificationRunState"

let vr_state_as_completed =
  Schema.add_type verification_run_state_typ verification_run_completed_typ

let vr_state_as_running =
  Schema.add_type verification_run_state_typ verification_run_running_typ

type goal_verification_run_completed_view = {
  gvr_outcome : Goal_verification_run_registry.outcome;
  gvr_evaluated_verdict : Goal_verification_run_registry.evaluated_verdict option;
  gvr_evaluator_runtime : string option;
  gvr_elapsed_seconds : float;
  gvr_tools : Verification_run_registry.tool_observation list;
}

let goal_verification_review_kind_typ =
  Schema.enum "GoalVerificationReviewKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (goal_verification_review_kind_name v) ~value:v)
         all_of_goal_verification_review_kind)

let goal_evaluated_verdict_decision_typ =
  Schema.enum "GoalEvaluatedVerdictDecision"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (goal_evaluated_verdict_decision_name v) ~value:v)
         all_of_goal_evaluated_verdict_decision)

let goal_evaluated_verdict_typ =
  Schema.obj "GoalEvaluatedVerdict"
    ~fields:
      [ Schema.field "decision"
          ~typ:(Schema.non_null goal_evaluated_verdict_decision_typ)
          ~args:Arg.[]
          ~resolve:(fun _
              (v : Goal_verification_run_registry.evaluated_verdict) ->
            match v with
            | Goal_verification_run_registry.Approved _ -> Gevd_approved
            | Goal_verification_run_registry.Rejected _ -> Gevd_rejected)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _
              (v : Goal_verification_run_registry.evaluated_verdict) ->
            match v with
            | Goal_verification_run_registry.Approved { reason }
            | Goal_verification_run_registry.Rejected { reason } ->
                reason)
      ]

let goal_verification_outcome_reviewed_typ =
  Schema.obj "GoalVerificationOutcomeReviewed"
    ~fields:
      [ Schema.field "reviewed"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_verification_outcome_committed_typ =
  Schema.obj "GoalVerificationOutcomeCommitted"
    ~fields:
      [ Schema.field "committed"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_verification_outcome_superseded_typ =
  string_field_obj "GoalVerificationOutcomeSuperseded" "detail"

let goal_verification_outcome_deferred_typ =
  string_field_obj "GoalVerificationOutcomeDeferred" "detail"

let goal_verification_outcome_raised_typ =
  string_field_obj "GoalVerificationOutcomeRaised" "detail"

let goal_verification_outcome_review_cancelled_typ =
  string_field_obj "GoalVerificationOutcomeReviewCancelled" "detail"

let goal_verification_outcome_typ :
    (ctx, [ `GoalVerificationOutcome ]) Schema.abstract_typ =
  Schema.union "GoalVerificationOutcome"

let gvo_as_committed =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_committed_typ

let gvo_as_deferred =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_deferred_typ

let gvo_as_raised =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_raised_typ

let gvo_as_review_cancelled =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_review_cancelled_typ

let gvo_as_reviewed =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_reviewed_typ

let gvo_as_superseded =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_superseded_typ

let wrap_goal_verification_outcome = function
  | Goal_verification_run_registry.Reviewed -> gvo_as_reviewed ()
  | Goal_verification_run_registry.Committed -> gvo_as_committed ()
  | Goal_verification_run_registry.Superseded { detail } ->
      gvo_as_superseded detail
  | Goal_verification_run_registry.Deferred { detail } -> gvo_as_deferred detail
  | Goal_verification_run_registry.Raised { detail } -> gvo_as_raised detail
  | Goal_verification_run_registry.Review_cancelled { detail } ->
      gvo_as_review_cancelled detail

let goal_verification_run_running_typ =
  Schema.obj "GoalVerificationRunRunning"
    ~fields:
      [ Schema.field "running"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_verification_run_completed_typ =
  Schema.obj "GoalVerificationRunCompleted"
    ~fields:
      [ Schema.field "outcome"
          ~typ:(Schema.non_null goal_verification_outcome_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            wrap_goal_verification_outcome c.gvr_outcome)
      ; Schema.field "evaluatedVerdict"
          ~typ:goal_evaluated_verdict_typ
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            c.gvr_evaluated_verdict)
      ; Schema.field "evaluatorRuntime"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            c.gvr_evaluator_runtime)
      ; Schema.field "elapsedSeconds"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            c.gvr_elapsed_seconds)
      ; Schema.field "tools"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null verification_tool_observation_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            c.gvr_tools)
      ]

let goal_verification_run_state_typ :
    (ctx, [ `GoalVerificationRunState ]) Schema.abstract_typ =
  Schema.union "GoalVerificationRunState"

let gvr_state_as_completed =
  Schema.add_type goal_verification_run_state_typ
    goal_verification_run_completed_typ

let gvr_state_as_running =
  Schema.add_type goal_verification_run_state_typ
    goal_verification_run_running_typ

let goal_verification_review_run_key_codec =
  make_timed_id_key_codec ~prefix:"GoalVerificationReviewRun"

let goal_verification_review_run_key (run : Goal_verification_run_registry.run)
    =
  (run.started_at, run.run_id)

(* One Goal's review runs in connection order. A skipped scan names no Goal,
   so it belongs to none. *)
let goal_review_runs (live : live_ctx) ~goal_id =
  (load_goal_verification_runs_memoized live).mgvr_rows
  |> List.filter_map (function
       | Goal_verification_run_registry.Review run
         when String.equal run.goal_id goal_id ->
           Some run
       | Goal_verification_run_registry.Review _
       | Goal_verification_run_registry.Scan_skipped _ ->
           None)
  |> List.sort (fun a b ->
         goal_verification_review_run_key_codec.compare_key
           (goal_verification_review_run_key a)
           (goal_verification_review_run_key b))

let goal_verification_review_run_total_count_doc =
  Printf.sprintf
    "Count of this Goal's review runs that the verification-run registry still \
     holds. Across every Goal the registry keeps the %d completed review runs \
     with the newest startedAt and the runs still running in this server \
     process. Older completed runs leave this count as newer ones complete. \
     A restart drops the running ones until the verifier publishes them \
     again."
    Goal_verification_run_registry.max_completed_retained

type task_claimed_view = {
  tc_assignee : string;
  tc_claimed_at : string;
}

type task_in_progress_view = {
  tip_assignee : string;
  tip_started_at : string;
}

type task_awaiting_verification_view = {
  tav_assignee : string;
  tav_started_at : string;
  tav_submitted_at : string;
  tav_verification_id : string;
}

type task_done_view = {
  td_assignee : string;
  td_completed_at : string;
  td_notes : string option;
}

type task_cancelled_view = {
  tcan_cancelled_by : string;
  tcan_cancelled_at : string;
  tcan_reason : string option;
}

type tasks_snapshot = {
  ts_generated_at : string;
  ts_tasks : Masc_domain.task list;
  ts_backlog : task_backlog_counts;
}

let task_todo_typ =
  Schema.obj "TaskTodo"
    ~fields:
      [ Schema.field "todo"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let task_claimed_typ =
  Schema.obj "TaskClaimed"
    ~fields:
      [ Schema.field "assignee"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_claimed_view) -> v.tc_assignee)
      ; Schema.field "claimedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_claimed_view) -> v.tc_claimed_at)
      ]

let task_in_progress_typ =
  Schema.obj "TaskInProgress"
    ~fields:
      [ Schema.field "assignee"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_in_progress_view) -> v.tip_assignee)
      ; Schema.field "startedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_in_progress_view) -> v.tip_started_at)
      ]

let task_done_typ =
  Schema.obj "TaskDone"
    ~fields:
      [ Schema.field "assignee"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_done_view) -> v.td_assignee)
      ; Schema.field "completedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_done_view) -> v.td_completed_at)
      ; Schema.field "notes"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_done_view) -> v.td_notes)
      ]

let task_cancelled_typ =
  Schema.obj "TaskCancelled"
    ~fields:
      [ Schema.field "cancelledBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_cancelled_view) -> v.tcan_cancelled_by)
      ; Schema.field "cancelledAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_cancelled_view) -> v.tcan_cancelled_at)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_cancelled_view) -> v.tcan_reason)
      ]

let task_lifecycle_typ : (ctx, [ `TaskLifecycle ]) Schema.abstract_typ =
  Schema.union "TaskLifecycle"

let lifecycle_as_todo = Schema.add_type task_lifecycle_typ task_todo_typ
let lifecycle_as_claimed = Schema.add_type task_lifecycle_typ task_claimed_typ

let lifecycle_as_in_progress =
  Schema.add_type task_lifecycle_typ task_in_progress_typ

let lifecycle_as_done = Schema.add_type task_lifecycle_typ task_done_typ

let lifecycle_as_cancelled =
  Schema.add_type task_lifecycle_typ task_cancelled_typ

let task_contract_typ =
  Schema.obj "TaskContract"
    ~fields:
      [ Schema.field "completionContract"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Masc_domain.task_contract) ->
            c.completion_contract)
      ; Schema.field "requiredEvidence"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Masc_domain.task_contract) -> c.required_evidence)
      ; Schema.field "inspectGateEvidence"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Masc_domain.task_contract) ->
            c.inspect_gate_evidence)
      ; Schema.field "verifyGateEvidence"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Masc_domain.task_contract) ->
            c.verify_gate_evidence)
      ]

let task_key_codec : (string * string) Graphql_relay_connection.key_codec =
  {
    prefix = "Task";
    encode_key =
      (fun (created_at, task_id) ->
        Base64.encode_string created_at ^ ":" ^ task_id);
    decode_key =
      (fun raw ->
        match String.index_opt raw ':' with
        | None -> Error "Missing Task cursor separator"
        | Some sep ->
            let b64_ts = String.sub raw 0 sep in
            let task_id =
              String.sub raw (sep + 1) (String.length raw - sep - 1)
            in
            if String.length task_id = 0 then Error "Empty Task cursor id"
            else
              (match Base64.decode b64_ts with
               | Error _ -> Error "Invalid Task cursor timestamp"
               | Ok created_at -> Ok (created_at, task_id)));
    equal_key =
      (fun (c1, id1) (c2, id2) ->
        String.equal c1 c2 && String.equal id1 id2);
    compare_key =
      (fun (c1, id1) (c2, id2) ->
        match String.compare c2 c1 with
        | 0 -> String.compare id2 id1
        | order -> order);
  }

let sort_tasks_for_connection (tasks : Masc_domain.task list) :
    Masc_domain.task list =
  List.sort
    (fun (a : Masc_domain.task) (b : Masc_domain.task) ->
      task_key_codec.compare_key (a.created_at, a.id) (b.created_at, b.id))
    tasks

(* ------------------------------------------------------------------------- *)
(* Mutually recursive entity graph (Goal <-> Task <-> VerificationRun)       *)
(* ------------------------------------------------------------------------- *)

type entity_graph_types = {
  eg_goal_typ : (ctx, Goal_store.goal option) Schema.typ;
  eg_task_typ : (ctx, Masc_domain.task option) Schema.typ;
  eg_task_connection_typ :
    (ctx, Masc_domain.task Graphql_relay_connection.connection option) Schema.typ;
  eg_verification_run_typ :
    (ctx, Verification_run_registry.run option) Schema.typ;
  eg_goal_verification_review_run_typ :
    (ctx, Goal_verification_run_registry.run option) Schema.typ;
  eg_verification_run_result_typ :
    (ctx, [ `VerificationRunResult ]) Schema.abstract_typ;
  wrap_verification_run_result :
    Verification_run_registry.run option ->
    (ctx, [ `VerificationRunResult ]) Schema.abstract_value;
}

type task_rejection_delivery =
  | Task_rejection_awaiting_delivery
  | Task_rejection_delivered

let task_rejection_delivery_typ =
  Schema.enum "TaskRejectionDelivery"
    ~values:
      [ Schema.enum_value "AWAITING_DELIVERY"
          ~value:Task_rejection_awaiting_delivery
      ; Schema.enum_value "DELIVERED" ~value:Task_rejection_delivered
      ]

let task_unanswered_rejection_typ =
  Schema.obj "TaskUnansweredRejection"
    ~fields:
      [ Schema.field "committedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Workspace.unanswered_rejection) ->
            (Workspace.rejection_of_unanswered u).committed_at)
      ; Schema.field "delivery"
          ~typ:(Schema.non_null task_rejection_delivery_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Workspace.unanswered_rejection) ->
            match u with
            | Workspace.Rejection_awaiting_delivery _ ->
                Task_rejection_awaiting_delivery
            | Workspace.Rejection_delivered _ -> Task_rejection_delivered)
      ]

(* A Task's committed rejections that named flaws, oldest first, each with
   how its flaws compare with the chain's baseline (RFC
   a-production-template-brings-qualified-desks-and-typed-checks D5).

   A flaw's id is the field [flawId]. A TaskFlaw is no Node, and a client
   store keys an object by its [id] field, while one id names a different
   flaw on each row that uses it. *)
let task_flaw_typ =
  Schema.obj "TaskFlaw"
    ~fields:
      [ Schema.field "flawId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (flaw : Rejection_flaws.flaw) -> flaw.id)
      ; Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (flaw : Rejection_flaws.flaw) -> flaw.description)
      ]

let task_flaws_typ = Schema.non_null (Schema.list (Schema.non_null task_flaw_typ))

let task_flaw_progress_first_typ =
  Schema.obj "TaskFlawProgressFirst"
    ~fields:
      [ Schema.field "first"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let task_flaw_progress_shrunk_typ =
  Schema.obj "TaskFlawProgressShrunk"
    ~fields:
      [ Schema.field "shrunk"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let task_flaw_progress_not_shrinking_typ =
  Schema.obj "TaskFlawProgressNotShrinking"
    ~fields:
      [ Schema.field "previous"
          ~doc:"The baseline's flaws: the latest earlier rejection that shrank or came first."
          ~typ:task_flaws_typ
          ~args:Arg.[]
          ~resolve:(fun _ (previous : Rejection_flaws.t) ->
            Rejection_flaws.to_list previous)
      ]

let task_flaw_progress_typ : (ctx, [ `TaskFlawProgress ]) Schema.abstract_typ =
  Schema.union "TaskFlawProgress"

let flaw_progress_as_first =
  Schema.add_type task_flaw_progress_typ task_flaw_progress_first_typ

let flaw_progress_as_shrunk =
  Schema.add_type task_flaw_progress_typ task_flaw_progress_shrunk_typ

let flaw_progress_as_not_shrinking =
  Schema.add_type task_flaw_progress_typ task_flaw_progress_not_shrinking_typ

let wrap_task_flaw_progress = function
  | Masc_domain.Flaw_rejection.First -> flaw_progress_as_first ()
  | Masc_domain.Flaw_rejection.Shrunk -> flaw_progress_as_shrunk ()
  | Masc_domain.Flaw_rejection.Not_shrinking { previous } ->
      flaw_progress_as_not_shrinking previous

let task_flaw_rejection_typ =
  Schema.obj "TaskFlawRejection"
    ~fields:
      [ Schema.field "verificationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            row.verification_id)
      ; Schema.field "authorityKind"
          ~typ:(Schema.non_null completion_authority_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            match row.authority with
            | Masc_domain.System_llm_agent _ -> Ak_system_llm_agent
            | Masc_domain.Human_operator _ -> Ak_human_operator)
      ; Schema.field "authorityActor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            Masc_domain.completion_authority_actor row.authority)
      ; Schema.field "flaws"
          ~doc:"In the order the rejection named them."
          ~typ:task_flaws_typ
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            Rejection_flaws.to_list row.flaws)
      ; Schema.field "progress"
          ~typ:(Schema.non_null task_flaw_progress_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            wrap_task_flaw_progress row.progress)
      ; Schema.field "rejectedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            row.rejected_at)
      ]

let task_handoff_decoded_typ =
  Schema.obj "TaskHandoffDecoded"
    ~fields:
      [ Schema.field "summary"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) -> h.summary)
      ; Schema.field "reason" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) -> h.reason)
      ; Schema.field "nextStep" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) -> h.next_step)
      ; Schema.field "failureMode" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) ->
            h.failure_mode)
      ; Schema.field "evidenceRefs"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) ->
            h.evidence_refs)
      ; Schema.field "updatedAt" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) ->
            h.updated_at)
      ; Schema.field "updatedBy" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) ->
            h.updated_by)
      ]

let task_handoff_unreadable_typ =
  Schema.obj "TaskHandoffUnreadable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let task_handoff_typ : (ctx, [ `TaskHandoff ]) Schema.abstract_typ =
  Schema.union "TaskHandoff"

let task_handoff_as_decoded =
  Schema.add_type task_handoff_typ task_handoff_decoded_typ

let task_handoff_as_unreadable =
  Schema.add_type task_handoff_typ task_handoff_unreadable_typ

let wrap_task_handoff = function
  | Masc_domain.Handoff_decoded h -> task_handoff_as_decoded h
  | Masc_domain.Handoff_unreadable { raw = _; reason } ->
      task_handoff_as_unreadable reason

(* Goal, Task, TaskConnection, VerificationRun and GoalVerificationReviewRun
   fields are defined inside this [Schema.fix] block so their cross-entity
   edges can reference one another without cycles. A proof verdict names the
   review run that produced it, and that run names its Goal, so the verdict
   types and the completion states that hold them are built here too. *)
let entity_graph : entity_graph_types =
  Schema.fix (fun recurse ->
      let task_awaiting_verification_typ =
        recurse.obj "TaskAwaitingVerification" ~fields:(fun self ->
            [ Schema.field "assignee"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : task_awaiting_verification_view) ->
                  v.tav_assignee)
            ; Schema.field "startedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : task_awaiting_verification_view) ->
                  v.tav_started_at)
            ; Schema.field "submittedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : task_awaiting_verification_view) ->
                  v.tav_submitted_at)
            ; Schema.field "verificationId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : task_awaiting_verification_view) ->
                  v.tav_verification_id)
            ; Schema.io_field "verificationRun"
                ~typ:(Schema.non_null self.eg_verification_run_result_typ)
                ~args:Arg.[]
                ~resolve:(fun info (v : task_awaiting_verification_view) ->
                  match
                    authorize_entry info.ctx ~parent:"Node"
                      ~field:(node_type_name Verification_run_node)
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           let vr = load_verification_runs_memoized live in
                           Ok
                             (self.wrap_verification_run_result
                                (StringMap.find_opt v.tav_verification_id
                                   vr.mvr_by_id))))
            ])
      in
      let lifecycle_as_awaiting_verification =
        Schema.add_type task_lifecycle_typ task_awaiting_verification_typ
      in
      let wrap_task_lifecycle = function
        | Masc_domain.Todo -> lifecycle_as_todo ()
        | Masc_domain.Claimed { assignee; claimed_at } ->
            lifecycle_as_claimed
              { tc_assignee = assignee; tc_claimed_at = claimed_at }
        | Masc_domain.InProgress { assignee; started_at } ->
            lifecycle_as_in_progress
              { tip_assignee = assignee; tip_started_at = started_at }
        | Masc_domain.AwaitingVerification
            { assignee; started_at; submitted_at; verification_id } ->
            lifecycle_as_awaiting_verification
              {
                tav_assignee = assignee;
                tav_started_at = started_at;
                tav_submitted_at = submitted_at;
                tav_verification_id = verification_id;
              }
        | Masc_domain.Done { assignee; completed_at; notes } ->
            lifecycle_as_done
              {
                td_assignee = assignee;
                td_completed_at = completed_at;
                td_notes = notes;
              }
        | Masc_domain.Cancelled { cancelled_by; cancelled_at; reason } ->
            lifecycle_as_cancelled
              {
                tcan_cancelled_by = cancelled_by;
                tcan_cancelled_at = cancelled_at;
                tcan_reason = reason;
              }
      in
      let eg_task_typ =
        recurse.obj (node_type_name Task_node) ~fields:(fun self ->
            [ Schema.field "id"
                ~typ:(Schema.non_null Schema.guid)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) ->
                  encode_global_id Task_node t.id)
            ; Schema.field "taskId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.id)
            ; Schema.field "title"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.title)
            ; Schema.field "description"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.description)
            ; Schema.field "priority"
                ~typ:(Schema.non_null Schema.int)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.priority)
            ; Schema.field "createdAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.created_at)
            ; Schema.field "lastTransitionAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) ->
                  Masc_domain.task_last_transition_at t)
            ; Schema.io_field "goalId"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun info (t : Masc_domain.task) ->
                  let live = require_live info.ctx in
                  load_task_goal_map_memoized live
                  |> Result.map (fun task_goal_map ->
                         match
                           Workspace_goal_index.goals_for_task_in_map
                             task_goal_map ~task_id:t.id
                         with
                         | goal_id :: _ -> Some goal_id
                         | [] -> None)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.field "lifecycle"
                ~typ:(Schema.non_null task_lifecycle_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) ->
                  wrap_task_lifecycle t.task_status)
            ; Schema.field "contract"
                ~typ:task_contract_typ
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.contract)
            ; Schema.io_field "goal"
                ~typ:self.eg_goal_typ
                ~args:Arg.[]
                ~resolve:(fun info (t : Masc_domain.task) ->
                  match
                    authorize_entry info.ctx ~parent:"Node"
                      ~field:(node_type_name Goal_node)
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           (match load_task_goal_map_memoized live with
                            | Error detail -> Error (Gql_field_error.Failed detail)
                            | Ok task_goal_map ->
                                (match
                                   Workspace_goal_index.goals_for_task_in_map
                                     task_goal_map ~task_id:t.id
                                 with
                                 | [] -> Ok None
                                 | goal_id :: _ ->
                                     (match load_goals_memoized live with
                                      | Error unavailable ->
                                          Error
                                            (Gql_field_error.Failed
                                               (Goal_store.unavailable_to_string
                                                  unavailable))
                                      | Ok mg ->
                                          Ok (StringMap.find_opt goal_id mg.mg_by_id))))))
            ; Schema.io_field "unansweredRejection"
                ~typ:task_unanswered_rejection_typ
                ~args:Arg.[]
                ~resolve:(fun info (t : Masc_domain.task) ->
                  let live = require_live info.ctx in
                  load_tasks_memoized live
                  |> Result.map (fun mt ->
                         StringMap.find_opt t.id mt.mt_unanswered_by_task_id)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.field "flawRejections"
                ~doc:
                  "The Task's committed rejections that named flaws, oldest \
                   first."
                ~typ:
                  (Schema.non_null
                     (Schema.list (Schema.non_null task_flaw_rejection_typ)))
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.flaw_rejections)
            ; Schema.field "handoff"
                ~typ:task_handoff_typ
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) ->
                  Option.map wrap_task_handoff t.handoff_context)
              (* Every field that returns a Task has checked CanReadState.
                 The history needs no more than that, so this field checks
                 no permission of its own. *)
            ; Schema.io_field "history"
                ~doc:
                  "This Task's change history, newest dated file first. When \
                   the stores cannot be read far enough to fill the page, the \
                   connection's problem says why, next to empty edges."
                ~typ:(Schema.non_null task_history_connection_typ)
                ~args:
                  Arg.
                    [ Arg.arg "first" ~typ:(Arg.non_null Arg.int)
                    ; Arg.arg "after" ~typ:Arg.string
                    ]
                ~resolve:(fun info (t : Masc_domain.task) first after ->
                  let live = require_live info.ctx in
                  (* Charged by the size asked for, before the read. A list
                     of Tasks resolves this field once per Task even after
                     one of them failed, and each read opens the dated
                     files. *)
                  Result.bind (consume_entity_edge_budget live first)
                    (fun () ->
                      Domain_pool_ref.submit_io_or_inline
                        ~name:"Graphql_api.Task.history" (fun () ->
                          Graphql_task_history.read
                            ~config:live.workspace_config ~task_id:t.id ~first
                            ~after)
                      |> Result.map_error (fun refusal ->
                             Gql_field_error.Failed
                               (Graphql_task_history.refusal_message refusal))))
            ])
      in
      let task_edge_typ =
        recurse.obj "TaskEdge" ~fields:(fun self ->
            [ Schema.field "cursor"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _
                              (e : Masc_domain.task Graphql_relay_connection.edge) ->
                  e.cursor)
            ; Schema.field "node"
                ~typ:(Schema.non_null self.eg_task_typ)
                ~args:Arg.[]
                ~resolve:(fun _
                              (e : Masc_domain.task Graphql_relay_connection.edge) ->
                  e.node)
            ])
      in
      let eg_task_connection_typ =
        recurse.obj "TaskConnection" ~fields:(fun _self ->
            [ Schema.field "edges"
                ~typ:
                  (Schema.non_null (Schema.list (Schema.non_null task_edge_typ)))
                ~args:Arg.[]
                ~resolve:(fun _
                              (c :
                                Masc_domain.task
                                Graphql_relay_connection.connection) ->
                  c.edges)
            ; Schema.field "pageInfo"
                ~typ:(Schema.non_null page_info_typ)
                ~args:Arg.[]
                ~resolve:(fun _
                              (c :
                                Masc_domain.task
                                Graphql_relay_connection.connection) ->
                  c.page_info)
            ; Schema.field "totalCount"
                ~doc:"Count of tasks in this backlog snapshot."
                ~typ:(Schema.non_null Schema.int)
                ~args:Arg.[]
                ~resolve:(fun _
                              (c :
                                Masc_domain.task
                                Graphql_relay_connection.connection) ->
                  c.total_count)
            ])
      in
      let eg_goal_verification_review_run_typ =
        recurse.obj (node_type_name Goal_verification_review_run_node)
          ~fields:(fun self ->
            [ Schema.field "id"
                ~typ:(Schema.non_null Schema.guid)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  encode_global_id Goal_verification_review_run_node r.run_id)
            ; Schema.field "runId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.run_id)
            ; Schema.field "goalId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.goal_id)
            ; Schema.field "requestId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.request_id)
            ; Schema.field "criterion"
                ~typ:(Schema.non_null goal_criterion_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.criterion)
            ; Schema.field "reviewKind"
                ~typ:(Schema.non_null goal_verification_review_kind_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  goal_verification_review_kind_of r.review_kind)
            ; Schema.field "authorityActor"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.authority_actor)
            ; Schema.field "startedAt"
                ~typ:(Schema.non_null Schema.float)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.started_at)
            ; Schema.field "state"
                ~typ:(Schema.non_null goal_verification_run_state_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  match r.status with
                  | Goal_verification_run_registry.Running ->
                      gvr_state_as_running ()
                  | Goal_verification_run_registry.Completed
                      { outcome; evaluated_verdict; evaluator_runtime;
                        elapsed_s; tools } ->
                      gvr_state_as_completed
                        {
                          gvr_outcome = outcome;
                          gvr_evaluated_verdict = evaluated_verdict;
                          gvr_evaluator_runtime = evaluator_runtime;
                          gvr_elapsed_seconds = elapsed_s;
                          gvr_tools = tools;
                        })
            ; Schema.io_field "goal"
                ~typ:self.eg_goal_typ
                ~args:Arg.[]
                ~resolve:(fun info (r : Goal_verification_run_registry.run) ->
                  match
                    authorize_entry info.ctx ~parent:"Node"
                      ~field:(node_type_name Goal_node)
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           (match load_goals_memoized live with
                            | Error unavailable ->
                                Error
                                  (Gql_field_error.Failed
                                     (Goal_store.unavailable_to_string unavailable))
                            | Ok mg ->
                                Ok (StringMap.find_opt r.goal_id mg.mg_by_id))))
            ])
      in
      let goal_verification_review_run_as_result =
        Schema.add_type goal_verification_review_run_result_typ
          eg_goal_verification_review_run_typ
      in
      let wrap_goal_verification_review_run_result = function
        | Some run -> goal_verification_review_run_as_result run
        | None ->
            goal_verification_review_run_unavailable_as_result Vru_absent
      in
      let goal_verification_review_run_connection_typ =
        make_connection_typ ~prefix:"GoalVerificationReviewRun"
          ~total_count_doc:goal_verification_review_run_total_count_doc
          eg_goal_verification_review_run_typ
      in
      let goal_proof_verdict_typ =
        Schema.obj "GoalProofVerdict"
          ~fields:
            [ Schema.field "requestId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) -> v.request_id)
            ; Schema.field "criterion"
                ~typ:(Schema.non_null goal_criterion_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) -> v.criterion)
            ; Schema.field "verificationRunId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) ->
                  v.verification_run_id)
            ; Schema.io_field "verificationRun"
                ~doc:
                  "The review run that produced this verdict, while the \
                   verification-run registry holds it, as an unavailable \
                   member once retention has dropped the run or, after a \
                   restart, until the verifier publishes it again."
                ~typ:(Schema.non_null goal_verification_review_run_result_typ)
                ~args:Arg.[]
                ~resolve:(fun info (v : Goal_verification.verdict) ->
                  match
                    authorize_entry info.ctx ~parent:"Node"
                      ~field:(node_type_name Goal_verification_review_run_node)
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           Ok
                             (wrap_goal_verification_review_run_result
                                (retained_review_run live
                                   ~run_id:v.verification_run_id))))
            ; Schema.field "authorityKind"
                ~typ:(Schema.non_null completion_authority_kind_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) ->
                  match v.authority with
                  | Masc_domain.System_llm_agent _ -> Ak_system_llm_agent
                  | Masc_domain.Human_operator _ -> Ak_human_operator)
            ; Schema.field "actor"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) ->
                  match v.authority with
                  | Masc_domain.System_llm_agent { agent_run_id } -> agent_run_id
                  | Masc_domain.Human_operator { operator_id } -> operator_id)
            ; Schema.field "evidence"
                ~typ:(Schema.non_null evidence_reference_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) ->
                  wrap_evidence_reference
                    (evidence_reference_or_unresolvable v.evidence))
            ; Schema.field "recordedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) -> v.recorded_at)
            ]
      in
      let goal_proof_proven_typ =
        Schema.obj "GoalProofProven"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : proof_proven_view) -> p.verdict)
            ; Schema.field "timing"
                ~typ:goal_confirmation_timing_typ
                ~args:Arg.[]
                ~resolve:(fun _ (p : proof_proven_view) ->
              Option.map timing_as_goal_confirmation_timing p.timing)
            ]
      in
      let goal_proof_refuted_typ =
        Schema.obj "GoalProofRefuted"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : proof_refuted_view) -> p.verdict)
            ; Schema.field "reason"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun _ (p : proof_refuted_view) -> p.reason)
            ]
      in
      let goal_human_confirmed_typ =
        Schema.obj "GoalHumanConfirmed"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : human_confirmed_view) -> p.verdict)
            ; Schema.field "operatorId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (p : human_confirmed_view) -> p.operator_id)
            ; Schema.field "confirmedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (p : human_confirmed_view) -> p.confirmed_at)
            ; Schema.field "timing"
                ~typ:goal_confirmation_timing_typ
                ~args:Arg.[]
                ~resolve:(fun _ (p : human_confirmed_view) ->
              Option.map timing_as_goal_confirmation_timing p.timing)
            ]
      in
      let goal_historical_proof_proven_typ =
        Schema.obj "GoalHistoricalProofProven"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : proof_proven_view) -> p.verdict)
            ]
      in
      let goal_historical_human_confirmed_typ =
        Schema.obj "GoalHistoricalHumanConfirmed"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : human_confirmed_view) -> p.verdict)
            ; Schema.field "operatorId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (p : human_confirmed_view) -> p.operator_id)
            ; Schema.field "confirmedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (p : human_confirmed_view) -> p.confirmed_at)
            ]
      in
      let hist_as_proven =
        Schema.add_type goal_historical_completion_typ
          goal_historical_proof_proven_typ
      in
      let hist_as_refuted =
        Schema.add_type goal_historical_completion_typ goal_proof_refuted_typ
      in
      let hist_as_confirmed =
        Schema.add_type goal_historical_completion_typ
          goal_historical_human_confirmed_typ
      in
      let wrap_historical_completion = function
        | Goal_verification.Completion_idle -> None
        | Goal_verification.Proof_pending { requested_at; request_id; criterion } ->
            Some (hist_as_pending { request_id; requested_at; criterion })
        | Goal_verification.Proof_proven verdict ->
            Some (hist_as_proven { verdict; timing = None })
        | Goal_verification.Proof_refuted verdict ->
            let reason =
              match verdict.outcome with
              | Goal_verification.Refuted { reason } -> Some reason
              | Goal_verification.Proven -> None
            in
            Some (hist_as_refuted { verdict; reason })
        | Goal_verification.Human_confirmed (verdict, confirmation) ->
            Some
              (hist_as_confirmed
                 {
                   verdict;
                   operator_id = confirmation.operator_id;
                   confirmed_at = confirmation.confirmed_at;
                   timing = None;
                 })
      in
      let goal_stale_criterion_typ =
        Schema.obj "GoalStaleCriterion"
          ~fields:
            [ Schema.field "historicalCompletion"
                ~typ:goal_historical_completion_typ
                ~args:Arg.[]
                ~resolve:(fun _ (c : Goal_verification.completion_state) ->
                  wrap_historical_completion c)
            ]
      in
      let comp_as_proven =
        Schema.add_type goal_completion_state_typ goal_proof_proven_typ
      in
      let comp_as_refuted =
        Schema.add_type goal_completion_state_typ goal_proof_refuted_typ
      in
      let comp_as_confirmed =
        Schema.add_type goal_completion_state_typ goal_human_confirmed_typ
      in
      let comp_as_stale =
        Schema.add_type goal_completion_state_typ goal_stale_criterion_typ
      in
      let wrap_completion_state ~(goal : Goal_store.goal)
          (record : Goal_verification.record) =
        match Goal_verification.relation_for_goal ~goal record with
        | Goal_verification.Stale_criterion -> comp_as_stale record.completion
        | Goal_verification.Current ->
            (match record.completion with
             | Goal_verification.Completion_idle -> comp_as_idle ()
             | Goal_verification.Proof_pending { requested_at; request_id; criterion } ->
                 comp_as_pending { request_id; requested_at; criterion }
             | Goal_verification.Proof_proven verdict ->
                 comp_as_proven { verdict; timing = timing_for_proven ~goal verdict }
             | Goal_verification.Proof_refuted verdict ->
                 let reason =
                   match verdict.outcome with
                   | Goal_verification.Refuted { reason } -> Some reason
                   | Goal_verification.Proven -> None
                 in
                 comp_as_refuted { verdict; reason }
             | Goal_verification.Human_confirmed (verdict, confirmation) ->
                 comp_as_confirmed
                   {
                     verdict;
                     operator_id = confirmation.operator_id;
                     confirmed_at = confirmation.confirmed_at;
                     timing = timing_for_confirmed ~goal verdict confirmation;
                   })
      in
      let goal_verification_record_typ =
        Schema.obj "GoalVerificationRecord"
          ~fields:
            [ Schema.field "updatedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : verification_record_view) -> v.record.updated_at)
            ; Schema.field "completion"
                ~typ:(Schema.non_null goal_completion_state_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (v : verification_record_view) ->
                  wrap_completion_state ~goal:v.goal v.record)
            ; Schema.field "submittedEvidenceCount"
                ~typ:(Schema.non_null Schema.int)
                ~args:Arg.[]
                ~resolve:(fun _ (v : verification_record_view) ->
                  List.length v.record.submitted_evidence)
            ]
      in
      let verif_as_record =
        Schema.add_type goal_verification_result_typ goal_verification_record_typ
      in
      let verif_as_error =
        Schema.add_type goal_verification_result_typ
          goal_verification_ledger_error_typ
      in
      let eg_goal_typ =
        recurse.obj (node_type_name Goal_node) ~fields:(fun self ->
            [ Schema.field "id"
                ~typ:(Schema.non_null Schema.guid)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) ->
                  encode_global_id Goal_node g.id)
            ; Schema.field "goalId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.id)
            ; Schema.field "criterionRevision"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.criterion_revision)
            ; Schema.field "title"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.title)
            ; Schema.field "measure"
                ~typ:(Schema.non_null goal_measure_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) ->
                  wrap_goal_measure g.measure)
            ; Schema.field "procedure"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.procedure)
            ; Schema.field "dueDate"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.due_date)
            ; Schema.field "priority"
                ~typ:(Schema.non_null Schema.int)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.priority)
            ; Schema.field "phase"
                ~typ:(Schema.non_null goal_phase_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.phase)
            ; Schema.field "lastReviewNote"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.last_review_note)
            ; Schema.field "lastReviewAt"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.last_review_at)
            ; Schema.field "createdAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.created_at)
            ; Schema.field "updatedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.updated_at)
            ; Schema.field "criterionReview"
                ~typ:(Schema.non_null goal_criterion_review_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = require_live info.ctx in
                  criterion_review_as_goal_criterion_review
                    ((Lazy.force live.criterion_review_lookup) g))
            ; Schema.field "verification"
                ~typ:(Schema.non_null goal_verification_result_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = require_live info.ctx in
                  match (Lazy.force live.verification_lookup) g with
                  | Ok view -> verif_as_record view
                  | Error detail -> verif_as_error detail)
            ; Schema.field "measurement"
                ~typ:(Schema.non_null goal_measurement_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = require_live info.ctx in
                  goal_measurement_of (Lazy.force live.measurement_lookup) g)
            ; Schema.io_field "linkedTaskSummary"
                ~typ:(Schema.non_null goal_linked_task_summary_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = require_live info.ctx in
                  Lazy.force live.goal_links_lookup
                  |> Result.map (fun table -> (links_for_goal table g.id).summary)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.io_field "pendingApprovalCount"
                ~typ:(Schema.non_null Schema.int)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = require_live info.ctx in
                  Lazy.force live.goal_links_lookup
                  |> Result.map (fun table ->
                         (links_for_goal table g.id).pending_approval_count)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.io_field "linkedKeeperNames"
                ~typ:
                  (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = require_live info.ctx in
                  Lazy.force live.goal_links_lookup
                  |> Result.map (fun table ->
                         (links_for_goal table g.id).linked_keeper_names)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.io_field "activity"
                ~typ:(Schema.non_null goal_activity_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = require_live info.ctx in
                  Lazy.force live.goal_activity_lookup
                  |> Result.map (fun lookup ->
                         match lookup g with
                         | Activity_observed obs -> activity_as_observed obs
                         | Activity_unavailable detail ->
                             activity_as_unavailable detail)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.io_field "tasks"
                ~typ:
                  (Schema.non_null (Schema.list (Schema.non_null self.eg_task_typ)))
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  match
                    authorize_entry info.ctx ~parent:"Node"
                      ~field:(node_type_name Task_node)
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match Lazy.force live.goal_links_lookup with
                       | Error detail -> Error (Gql_field_error.Failed detail)
                       | Ok table ->
                           let tasks = (links_for_goal table g.id).linked_tasks in
                           Result.map (fun () -> tasks)
                             (consume_entity_edge_budget live (List.length tasks))))
            ; Schema.io_field
                ~doc:
                  "Relay cursor connection over canonical Task nodes linked to \
                   this Goal, ordered newest-first by (createdAt, taskId) with \
                   identity-anchored keyset cursors."
                "tasksConnection"
                ~typ:(Schema.non_null self.eg_task_connection_typ)
                ~args:
                  Arg.
                    [ Arg.arg "first" ~typ:Arg.int
                    ; Arg.arg "after" ~typ:Arg.string
                    ; Arg.arg "last" ~typ:Arg.int
                    ; Arg.arg "before" ~typ:Arg.string
                    ]
                ~resolve:(fun info (g : Goal_store.goal) first after last before ->
                  match
                    authorize_entry info.ctx ~parent:"Node"
                      ~field:(node_type_name Task_node)
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match Lazy.force live.goal_links_lookup with
                       | Error detail -> Error (Gql_field_error.Failed detail)
                       | Ok table ->
                           let tasks =
                             sort_tasks_for_connection
                               (links_for_goal table g.id).linked_tasks
                           in
                           (match
                              Graphql_relay_connection.slice_by_key
                                ~codec:task_key_codec
                                ~key_of:(fun (t : Masc_domain.task) ->
                                  (t.created_at, t.id))
                                ?first ?after ?last ?before tasks
                            with
                            | Error detail -> Error (Gql_field_error.Failed detail)
                            | Ok conn ->
                                Result.map (fun () -> conn)
                                  (consume_entity_edge_budget live
                                     (List.length
                                        conn.Graphql_relay_connection.edges)))))
            ; Schema.io_field
                ~doc:
                  "Relay cursor connection over this Goal's review runs that \
                   the verification-run registry still holds, newest first \
                   by (startedAt, runId)."
                "verificationRuns"
                ~typ:
                  (Schema.non_null goal_verification_review_run_connection_typ)
                ~args:
                  Arg.
                    [ Arg.arg "first" ~typ:Arg.int
                    ; Arg.arg "after" ~typ:Arg.string
                    ]
                ~resolve:(fun info (g : Goal_store.goal) first after ->
                  match
                    authorize_entry info.ctx ~parent:"Node"
                      ~field:(node_type_name Goal_verification_review_run_node)
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match
                         Graphql_relay_connection.slice_by_key
                           ~codec:goal_verification_review_run_key_codec
                           ~key_of:goal_verification_review_run_key ?first
                           ?after
                           (goal_review_runs live ~goal_id:g.id)
                       with
                       | Error detail -> Error (Gql_field_error.Failed detail)
                       | Ok conn ->
                           Result.map (fun () -> conn)
                             (consume_entity_edge_budget live
                                (List.length
                                   conn.Graphql_relay_connection.edges))))
            ; Schema.field "pushedToOperator"
                ~doc:
                  "Whether the server pushes this Goal's wait for a \
                   completion confirmation, while it awaits one, to the \
                   browsers of the operator's Admin accounts."
                ~typ:Schema.bool
                ~args:Arg.[]
                ~resolve:(fun _ (_ : Goal_store.goal) ->
                  Result.to_option
                    (Operator_wait_push.pushed
                       Operator_wait_push.Goal_confirmation))
            ])
      in
      let eg_verification_run_typ =
        recurse.obj (node_type_name Verification_run_node) ~fields:(fun self ->
            [ Schema.field "id"
                ~typ:(Schema.non_null Schema.guid)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  encode_global_id Verification_run_node r.verification_id)
            ; Schema.field "verificationId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  r.verification_id)
            ; Schema.field "taskId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) -> r.task_id)
            ; Schema.field "producer"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  r.producer)
            ; Schema.io_field "authorityKind"
                ~typ:(Schema.non_null completion_authority_kind_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  authority_kind_of_stored_string
                    (Verification_run_registry.authority_kind_to_string
                       r.authority_kind))
            ; Schema.field "authorityActor"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  r.authority_actor)
            ; Schema.field "startedAt"
                ~typ:(Schema.non_null Schema.float)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  r.started_at)
            ; Schema.field "state"
                ~typ:(Schema.non_null verification_run_state_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  match r.status with
                  | Verification_run_registry.Running -> vr_state_as_running ()
                  | Verification_run_registry.Completed
                      { outcome; evaluator_runtime; elapsed_s; tools } ->
                      vr_state_as_completed
                        {
                          vr_outcome = outcome;
                          vr_evaluator_runtime = evaluator_runtime;
                          vr_elapsed_seconds = elapsed_s;
                          vr_tools = tools;
                        })
            ; Schema.io_field "task"
                ~typ:self.eg_task_typ
                ~args:Arg.[]
                ~resolve:(fun info (r : Verification_run_registry.run) ->
                  match
                    authorize_entry info.ctx ~parent:"Node"
                      ~field:(node_type_name Task_node)
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           load_tasks_memoized live
                           |> Result.map (fun mt ->
                                  StringMap.find_opt r.task_id mt.mt_by_id)
                           |> Result.map_error Gql_field_error.failed))
            ])
      in
      let verification_run_as_result =
        Schema.add_type verification_run_result_typ eg_verification_run_typ
      in
      let wrap_verification_run_result = function
        | Some run -> verification_run_as_result run
        | None -> verification_run_unavailable_as_result Vru_absent
      in
      {
        eg_goal_typ;
        eg_task_typ;
        eg_task_connection_typ;
        eg_verification_run_typ;
        eg_goal_verification_review_run_typ;
        eg_verification_run_result_typ = verification_run_result_typ;
        wrap_verification_run_result;
      })

let goal_typ = entity_graph.eg_goal_typ
let goal_as_node = Schema.add_type node_typ goal_typ
let task_typ = entity_graph.eg_task_typ
let task_as_node = Schema.add_type node_typ task_typ
let task_connection_typ = entity_graph.eg_task_connection_typ
let verification_run_typ = entity_graph.eg_verification_run_typ
let verification_run_as_node = Schema.add_type node_typ verification_run_typ
let goal_verification_review_run_typ =
  entity_graph.eg_goal_verification_review_run_typ
let goal_verification_review_run_as_node =
  Schema.add_type node_typ goal_verification_review_run_typ

let goal_rollup_typ =
  Schema.obj "GoalRollup"
    ~fields:
      [ Schema.field "activeCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.active_count)
      ; Schema.field "verifyingCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.verifying_count)
      ; Schema.field "awaitingConfirmationCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) ->
            r.awaiting_confirmation_count)
      ; Schema.field "doneCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.done_count)
      ; Schema.field "droppedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.dropped_count)
      ; Schema.field "pausedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.paused_count)
      ; Schema.field "blockedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.blocked_count)
      ]

let task_backlog_counts_typ =
  Schema.obj "TaskBacklogCounts"
    ~fields:
      [ Schema.field "todo"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.todo)
      ; Schema.field "claimed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.claimed)
      ; Schema.field "inProgress"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.in_progress)
      ; Schema.field "awaitingVerification"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.awaiting_verification)
      ; Schema.field "done"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.done_count)
      ; Schema.field "cancelled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.cancelled)
      ]

let goal_unavailable_reason_kind_typ =
  Schema.enum "GoalUnavailableReasonKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (unavailable_reason_kind_name v) ~value:v)
         all_of_unavailable_reason_kind)

let goal_mirror_status_kind_typ =
  Schema.enum "GoalMirrorStatusKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (mirror_status_kind_name v) ~value:v)
         all_of_mirror_status_kind)

let goal_reset_step_kind_typ =
  Schema.enum "GoalResetStepKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (reset_step_kind_name v) ~value:v)
         all_of_reset_step_kind)

let goal_mirror_summary_typ =
  Schema.obj "GoalMirrorSummary"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null goal_mirror_status_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Goal_store.mirror_status) ->
            mirror_status_kind_of m)
      ; Schema.field "goalCount"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (m : Goal_store.mirror_status) ->
            match m with
            | Goal_store.Mirror_decodes { goal_count; _ } -> Some goal_count
            | Goal_store.Mirror_absent | Goal_store.Mirror_unreadable _
            | Goal_store.Mirror_nonregular _ | Goal_store.Mirror_rejected _ ->
                None)
      ]

let goal_store_unavailable_typ =
  Schema.obj "GoalStoreUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null goal_unavailable_reason_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) ->
            unavailable_reason_kind_of u.reason)
      ; Schema.field "field"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) ->
            match u.reason with
            | Goal_store.Schema_rejected { field; _ } -> Some field
            | Goal_store.Missing_after_init | Goal_store.Unreadable _
            | Goal_store.Nonregular _ | Goal_store.Not_json _ ->
                None)
      ; Schema.field "file"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) -> u.file)
      ; Schema.field "mirror"
          ~typ:(Schema.non_null goal_mirror_summary_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) -> u.mirror)
      ; Schema.field "resetStep"
          ~typ:(Schema.non_null goal_reset_step_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) ->
            reset_step_kind_of u.reset_step)
      ]

let planning_snapshot_typ =
  Schema.obj "PlanningSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : planning_snapshot) -> s.generated_at)
      ; Schema.field "goals"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null goal_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : planning_snapshot) -> s.goals)
      ; Schema.field "rollup"
          ~typ:(Schema.non_null goal_rollup_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : planning_snapshot) -> s.rollup)
      ; Schema.field "taskBacklog"
          ~typ:(Schema.non_null task_backlog_counts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : planning_snapshot) -> s.task_backlog)
      ]

let planning_result_typ : (ctx, [ `PlanningResult ]) Schema.abstract_typ =
  Schema.union "PlanningResult"

let planning_as_snapshot =
  Schema.add_type planning_result_typ planning_snapshot_typ

let planning_as_unavailable =
  Schema.add_type planning_result_typ goal_store_unavailable_typ

let approval_queue_unavailable_typ =
  Schema.obj "ApprovalQueueUnavailable"
    ~fields:
      [ Schema.field "title"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : Keeper_approval_queue_result.storage_error) ->
            Keeper_approval_queue_result.approval_queue_unavailable_title)
      ; Schema.field "operatorDetail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (err : Keeper_approval_queue_result.storage_error) ->
            Keeper_approval_queue_result.storage_error_to_string err)
      ]

let goal_task_links_unavailable_typ =
  Schema.obj "GoalTaskLinksUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : goal_task_links_unavailable_view) -> u.detail)
      ; Schema.field "goals"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null goal_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (u : goal_task_links_unavailable_view) -> u.goals)
      ]

let goals_snapshot_typ =
  Schema.obj "GoalsSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goals_snapshot) -> s.generated_at)
      ; Schema.field "goals"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null goal_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : goals_snapshot) -> s.goals)
      ; Schema.field "pendingApprovalsTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goals_snapshot) -> s.pending_approvals_total)
      ; Schema.field "rollup"
          ~typ:(Schema.non_null goal_rollup_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goals_snapshot) -> s.rollup)
      ]

let goals_result_typ : (ctx, [ `GoalsResult ]) Schema.abstract_typ =
  Schema.union "GoalsResult"

let goals_as_approval_queue_unavailable =
  Schema.add_type goals_result_typ approval_queue_unavailable_typ

let goals_as_store_unavailable =
  Schema.add_type goals_result_typ goal_store_unavailable_typ

let goals_as_task_links_unavailable =
  Schema.add_type goals_result_typ goal_task_links_unavailable_typ

let goals_as_snapshot =
  Schema.add_type goals_result_typ goals_snapshot_typ

let keeper_group_typ =
  Schema.obj (node_type_name Keeper_group_node)
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ (g : keeper_group_row) ->
            keeper_group_node_id g.group_name)
      ; Schema.field "groupId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (g : keeper_group_row) ->
            keeper_group_domain_id g.group_name)
      ; Schema.field "name"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (g : keeper_group_row) -> g.group_name)
      ; Schema.field "keepers"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (g : keeper_group_row) -> g.keepers)
      ]

let keeper_group_as_node = Schema.add_type node_typ keeper_group_typ

let keeper_groups_snapshot_typ =
  Schema.obj "KeeperGroupsSnapshot"
    ~fields:
      [ Schema.field "groups"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_group_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : keeper_groups_snapshot) -> s.groups)
      ; Schema.field "configuredKeeperNames"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : keeper_groups_snapshot) ->
            s.configured_keeper_names)
      ]

let keeper_groups_unavailable_typ =
  Schema.obj "KeeperGroupsUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> detail)
      ]

let keeper_groups_result_typ :
    (ctx, [ `KeeperGroupsResult ]) Schema.abstract_typ =
  Schema.union "KeeperGroupsResult"

let keeper_groups_as_snapshot =
  Schema.add_type keeper_groups_result_typ keeper_groups_snapshot_typ

let keeper_groups_as_unavailable =
  Schema.add_type keeper_groups_result_typ keeper_groups_unavailable_typ

(* ------------------------------------------------------------------------- *)
(* Verification runs & Goal verification runs                                *)
(* ------------------------------------------------------------------------- *)

type goal_verification_scan_skipped_view = {
  gvs_run_id : string;
  gvs_started_at : float;
  gvs_unavailable : Goal_store.unavailable;
}

type goal_verification_runs_snapshot = {
  gvr_generated_at : string;
  gvr_rows : Goal_verification_run_registry.row list;
}

let verification_run_key_codec =
  make_timed_id_key_codec ~prefix:"VerificationRun"

let verification_run_connection_typ =
  make_connection_typ ~prefix:"VerificationRun"
    ~total_count_doc:
      "Count of verification runs retained in this snapshot window (bounded by \
       registry retention, not an unbounded historical total)."
    verification_run_typ

let verification_runs_snapshot_typ =
  Schema.obj "VerificationRunsSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_runs_snapshot) -> s.vr_generated_at)
      ; Schema.field "runs"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null verification_run_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_runs_snapshot) -> s.vr_runs)
      ; keyset_connection_field
          ~doc:
            "Relay cursor connection over verification runs retained in this \
             snapshot window, ordered newest-first with identity-anchored \
             keyset cursors; totalCount reflects the retained snapshot window."
          ~name:"runsConnection" ~codec:verification_run_key_codec
          ~key_of:(fun (r : Verification_run_registry.run) ->
            (r.started_at, r.verification_id))
          ~map_node:Fun.id ~conn_typ:verification_run_connection_typ
          ~items:(fun (s : verification_runs_snapshot) -> s.vr_runs)
      ]

let verification_runs_unavailable_typ =
  Schema.obj "VerificationRunsUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> detail)
      ]

let verification_runs_result_typ :
    (ctx, [ `VerificationRunsResult ]) Schema.abstract_typ =
  Schema.union "VerificationRunsResult"

let verification_runs_as_snapshot =
  Schema.add_type verification_runs_result_typ verification_runs_snapshot_typ

let verification_runs_as_unavailable =
  Schema.add_type verification_runs_result_typ verification_runs_unavailable_typ

(* The request store, counted. [generatedAt] is read when the answer is built,
   as [VerificationRunsSnapshot.generatedAt] is. *)
type verification_summary_snapshot = {
  vs_generated_at : string;
  vs_summary : Verification_summary.t;
  vs_fd_observation : Keeper_fd_pressure.observation;
}

let verification_unreadable_request_typ =
  Schema.obj "VerificationUnreadableRequest"
    ~fields:
      [ Schema.field "path"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Verification.unreadable_request) ->
            u.Verification.unreadable_path)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Verification.unreadable_request) ->
            u.Verification.unreadable_detail)
      ]

let fd_observation_typ =
  Schema.obj "FdObservation"
    ~doc:
      "What this process has observed about file-descriptor pressure. It is a \
       record of facts and changes nothing a Keeper does."
    ~fields:
      [ Schema.field "processExhaustionTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.process_fd_exhaustion_observations_total)
      ; Schema.field "systemExhaustionTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.system_fd_exhaustion_observations_total)
      ; Schema.field "lastExhaustionAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.last_fd_exhaustion_ts)
      ; Schema.field "externalWarnTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.external_warn_total)
      ; Schema.field "externalCritTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.external_crit_total)
      ; Schema.field "lastExternalSignalAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.last_external_signal_ts)
      ; Schema.field "lastExternalSignalReason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.last_external_signal_reason)
      ]

let verification_summary_snapshot_typ =
  Schema.obj "VerificationSummary"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_summary_snapshot) ->
            s.vs_generated_at)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~doc:"Requests the current schema could read."
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_summary_snapshot) ->
            s.vs_summary.Verification_summary.total)
      ; Schema.field "unreadable"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null verification_unreadable_request_typ)))
          ~doc:
            "Stored files the current schema could not read. They are listed \
             beside total, so one bad file does not hide the others."
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_summary_snapshot) ->
            s.vs_summary.Verification_summary.unreadable)
      ; Schema.field "fdObservation"
          ~typ:(Schema.non_null fd_observation_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_summary_snapshot) ->
            s.vs_fd_observation)
      ]

let verification_summary_unavailable_typ =
  Schema.obj "VerificationSummaryUnavailable"
    ~doc:
      "The request directory itself could not be listed, so neither the total \
       nor the unreadable files are known."
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> detail)
      ]

let verification_summary_result_typ :
    (ctx, [ `VerificationSummaryResult ]) Schema.abstract_typ =
  Schema.union "VerificationSummaryResult"

let verification_summary_as_snapshot =
  Schema.add_type verification_summary_result_typ
    verification_summary_snapshot_typ

let verification_summary_as_unavailable =
  Schema.add_type verification_summary_result_typ
    verification_summary_unavailable_typ

(* ------------------------------------------------------------------------- *)
(* Verification evidence                                                     *)
(* ------------------------------------------------------------------------- *)

(* Why a submitted artifact could not be shown, closed over the store's
   reasons. The enum carries no payload (see the note on [Schema.enum] above),
   so the numbers and the text that go with a reason are fields of the item. *)
type verification_evidence_unreadable_code =
  | Evu_missing
  | Evu_not_regular_file
  | Evu_outside_worker_playground
  | Evu_invalid_utf8
  | Evu_symbolic_link
  | Evu_changed_during_read
  | Evu_read_error
  | Evu_too_large
  | Evu_storage_failed
[@@deriving enumerate]

let verification_evidence_unreadable_code_name = function
  | Evu_missing -> "MISSING"
  | Evu_not_regular_file -> "NOT_REGULAR_FILE"
  | Evu_outside_worker_playground -> "OUTSIDE_WORKER_PLAYGROUND"
  | Evu_invalid_utf8 -> "INVALID_UTF8"
  | Evu_symbolic_link -> "SYMBOLIC_LINK"
  | Evu_changed_during_read -> "CHANGED_DURING_READ"
  | Evu_read_error -> "READ_ERROR"
  | Evu_too_large -> "TOO_LARGE"
  | Evu_storage_failed -> "STORAGE_FAILED"

type verification_evidence_unreadable =
  { veu_reference : string
  ; veu_code : verification_evidence_unreadable_code
  ; veu_detail : string option  (** [READ_ERROR] and [STORAGE_FAILED]. *)
  ; veu_cap : int option  (** [TOO_LARGE]: the ceiling a text is read under. *)
  ; veu_at_least : int option  (** [TOO_LARGE]: the size the reader could name. *)
  }

let verification_evidence_unreadable_of ~reference
    (reason : Workspace_verification_store.evidence_read_failure) =
  let plain code =
    { veu_reference = reference
    ; veu_code = code
    ; veu_detail = None
    ; veu_cap = None
    ; veu_at_least = None
    }
  in
  match reason with
  | Workspace_verification_store.Evidence_missing -> plain Evu_missing
  | Evidence_not_regular_file -> plain Evu_not_regular_file
  | Evidence_outside_worker_playground -> plain Evu_outside_worker_playground
  | Evidence_invalid_utf8 -> plain Evu_invalid_utf8
  | Evidence_symbolic_link -> plain Evu_symbolic_link
  | Evidence_changed_during_read -> plain Evu_changed_during_read
  | Evidence_read_error detail ->
      { (plain Evu_read_error) with veu_detail = Some detail }
  | Too_large { cap; at_least } ->
      { (plain Evu_too_large) with
        veu_cap = Some cap
      ; veu_at_least = Some at_least
      }
  | Storage_failed detail ->
      { (plain Evu_storage_failed) with veu_detail = Some detail }

let verification_evidence_unreadable_code_typ =
  Schema.enum "VerificationEvidenceUnreadableCode"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (verification_evidence_unreadable_code_name v)
             ~value:v)
         all_of_verification_evidence_unreadable_code)

let verification_evidence_note_typ =
  Schema.obj "VerificationEvidenceNote"
    ~fields:
      [ Schema.field "content"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (content : string) -> content)
      ]

let verification_evidence_artifact_typ =
  Schema.obj "VerificationEvidenceArtifact"
    ~doc:"A text file, whole, up to the inline cap."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _content, _bytes) -> reference)
      ; Schema.field "content"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, content, _bytes) -> content)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _content, bytes) -> bytes)
      ]

let verification_evidence_stored_body_typ =
  Schema.obj "VerificationEvidenceStoredBody"
    ~doc:
      "A text over the inline cap, stored whole in the blob store. The item \
       carries its size and content address, not the text."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _bytes, _sha256) -> reference)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, bytes, _sha256) -> bytes)
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _bytes, sha256) -> sha256)
      ]

let verification_evidence_binary_typ =
  Schema.obj "VerificationEvidenceBinary"
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _bytes, _sha256, _format, _body) ->
            reference)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, bytes, _sha256, _format, _body) -> bytes)
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _bytes, sha256, _format, _body) -> sha256)
      ; Schema.field "format"
          ~doc:"The file kind as submitted. A word the store does not name is kept."
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _bytes, _sha256, format, _body) -> format)
      ; Schema.field "body"
          ~doc:"The path of the filed body, when one was filed."
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _bytes, _sha256, _format, body) -> body)
      ]

(* How a submission's files stand against the ones a check run saw. The enum
   carries no payload, so the files a state is about are fields beside it. *)
type verification_submitted_files_state =
  | Vsf_same_as_checked
  | Vsf_partly_checked
  | Vsf_differs_from_checked
  | Vsf_not_compared
[@@deriving enumerate]

let verification_submitted_files_state_name = function
  | Vsf_same_as_checked -> "SAME_AS_CHECKED"
  | Vsf_partly_checked -> "PARTLY_CHECKED"
  | Vsf_differs_from_checked -> "DIFFERS_FROM_CHECKED"
  | Vsf_not_compared -> "NOT_COMPARED"

let verification_submitted_files_state_of :
    Workspace_verification_store.checked_files ->
    verification_submitted_files_state = function
  | Workspace_verification_store.Same_as_checked -> Vsf_same_as_checked
  | Partly_checked _ -> Vsf_partly_checked
  | Differs_from_checked -> Vsf_differs_from_checked
  | Not_compared _ -> Vsf_not_compared

let verification_submitted_files_state_typ =
  Schema.enum "VerificationSubmittedFilesState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (verification_submitted_files_state_name v) ~value:v)
         all_of_verification_submitted_files_state)

let verification_uncompared_file_typ =
  Schema.obj "VerificationUncomparedFile"
    ~doc:"A file that the submission names and holds no bytes for."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _reason) -> reference)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, reason) -> reason)
      ]

let verification_evidence_check_typ =
  Schema.obj "VerificationEvidenceCheck"
    ~doc:"A group check's run, copied when the work was submitted."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _run, _files) -> reference)
      ; Schema.field "run"
          ~doc:"The run's record at submission, as a JSON object."
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, run, _files) ->
            Yojson.Safe.to_string (`Assoc run))
      ; Schema.field "submittedFiles"
          ~doc:"Whether the files the run saw are submitted as it saw them."
          ~typ:(Schema.non_null verification_submitted_files_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _run, files) ->
            verification_submitted_files_state_of files)
      ; Schema.field "uncheckedFiles"
          ~doc:"[PARTLY_CHECKED]: the submitted files the run did not see."
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _run, files) ->
            match (files : Workspace_verification_store.checked_files) with
            | Workspace_verification_store.Partly_checked { unchecked } ->
              Workspace_verification_store.unchecked_files unchecked
            | Same_as_checked | Differs_from_checked | Not_compared _ -> [])
      ; Schema.field "uncomparedFile"
          ~doc:"[NOT_COMPARED]: the file that left the question open."
          ~typ:verification_uncompared_file_typ
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _run, files) ->
            match (files : Workspace_verification_store.checked_files) with
            | Workspace_verification_store.Not_compared { reference; reason } ->
                Some (reference, reason)
            | Same_as_checked | Partly_checked _ | Differs_from_checked -> None)
      ]

let verification_evidence_collaboration_typ =
  Schema.obj "VerificationEvidenceCollaboration"
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _content, _sha256) -> reference)
      ; Schema.field "content"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, content, _sha256) -> content)
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _content, sha256) -> sha256)
      ]

let verification_evidence_unreadable_typ =
  Schema.obj "VerificationEvidenceUnreadable"
    ~doc:"An artifact the submission named and the store could not read."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) ->
            u.veu_reference)
      ; Schema.field "code"
          ~typ:(Schema.non_null verification_evidence_unreadable_code_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) -> u.veu_code)
      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) ->
            u.veu_detail)
      ; Schema.field "cap"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) -> u.veu_cap)
      ; Schema.field "atLeast"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) ->
            u.veu_at_least)
      ]

(* An item whose reference did not parse has no reference to name; the object
   has one field because a GraphQL object cannot have none. *)
let verification_evidence_invalid_reference_typ =
  Schema.obj "VerificationEvidenceInvalidReference"
    ~fields:
      [ Schema.field "invalidReference"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let verification_evidence_item_typ :
    (ctx, [ `VerificationEvidenceItem ]) Schema.abstract_typ =
  Schema.union "VerificationEvidenceItem"

let verification_evidence_as_note =
  Schema.add_type verification_evidence_item_typ verification_evidence_note_typ

let verification_evidence_as_artifact =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_artifact_typ

let verification_evidence_as_stored_body =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_stored_body_typ

let verification_evidence_as_binary =
  Schema.add_type verification_evidence_item_typ verification_evidence_binary_typ

let verification_evidence_as_check =
  Schema.add_type verification_evidence_item_typ verification_evidence_check_typ

let verification_evidence_as_collaboration =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_collaboration_typ

let verification_evidence_as_unreadable =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_unreadable_typ

let verification_evidence_as_invalid_reference =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_invalid_reference_typ

(* Every constructor of the store's item is named, so a new kind of evidence
   has to be given a GraphQL shape here. *)
let wrap_verification_evidence_item
    (item : Workspace_verification_store.submitted_evidence_item) =
  match item with
  | Workspace_verification_store.Evidence_note content ->
      verification_evidence_as_note content
  | Evidence_artifact { reference; content; bytes } ->
      verification_evidence_as_artifact (reference, content, bytes)
  | Evidence_artifact_body { reference; blob } ->
      verification_evidence_as_stored_body
        (reference, blob.Tool_output.bytes, blob.Tool_output.sha256)
  | Evidence_artifact_binary { reference; bytes; sha256; format; body } ->
      verification_evidence_as_binary
        ( reference
        , bytes
        , sha256
        , Workspace_verification_store.binary_format_to_string format
        , body )
  | Evidence_collaboration { reference; content; sha256 } ->
      verification_evidence_as_collaboration (reference, content, sha256)
  | Evidence_check { reference; run; files } ->
      verification_evidence_as_check (reference, run, files)
  | Evidence_artifact_unreadable { reference; reason } ->
      verification_evidence_as_unreadable
        (verification_evidence_unreadable_of ~reference reason)
  | Evidence_invalid_reference -> verification_evidence_as_invalid_reference ()

let verification_evidence_available_typ =
  Schema.obj "VerificationEvidenceAvailable"
    ~fields:
      [ Schema.field "items"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null verification_evidence_item_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ items -> List.map wrap_verification_evidence_item items)
      ]

let verification_evidence_unavailable_typ =
  Schema.obj "VerificationEvidenceUnavailable"
    ~doc:
      "The retained submission could not be read for this operator: it is not \
       there, belongs to another task, or its snapshot is invalid."
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let verification_evidence_access_typ :
    (ctx, [ `VerificationEvidenceAccess ]) Schema.abstract_typ =
  Schema.union "VerificationEvidenceAccess"

let verification_evidence_as_available =
  Schema.add_type verification_evidence_access_typ
    verification_evidence_available_typ

let verification_evidence_as_unavailable =
  Schema.add_type verification_evidence_access_typ
    verification_evidence_unavailable_typ

let verification_evidence_typ =
  Schema.obj "VerificationEvidence"
    ~doc:
      "One verification request's submitted evidence, read as the operator \
       the caller is."
    ~fields:
      [ Schema.field "taskId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            i.task_id)
      ; Schema.field "verificationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            i.verification_id)
      ; Schema.field "producer"
          ~doc:"The worker that submitted the request. Null when no request was read."
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            i.producer)
      ; Schema.io_field "authorityKind"
          ~typ:(Schema.non_null completion_authority_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            authority_kind_of_stored_string i.authority_kind)
      ; Schema.field "authorityActor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            i.authority_actor)
      ; Schema.field "access"
          ~typ:(Schema.non_null verification_evidence_access_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            match i.access with
            | Workspace_verification_store.Evidence_available { items; _ } ->
                verification_evidence_as_available items
            | Evidence_unavailable { request_id; reason } ->
                verification_evidence_as_unavailable
                  (Workspace_verification_store.evidence_access_failure_to_string
                     ~request_id reason))
      ]

let tasks_snapshot_typ =
  Schema.obj "TasksSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : tasks_snapshot) -> s.ts_generated_at)
      ; Schema.field "currentTasks"
          ~doc:
            "The tasks a screen lists: those that have not ended, in backlog \
             order, then the latest ones that ended in the last day."
          ~typ:(Schema.non_null (Schema.list (Schema.non_null task_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : tasks_snapshot) ->
            Task_visibility.listed
              (Task_visibility.current ~now:(Time_compat.now ()) s.ts_tasks))
      ; Schema.field "backlog"
          ~typ:(Schema.non_null task_backlog_counts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : tasks_snapshot) -> s.ts_backlog)
      ; keyset_connection_field
          ~doc:
            "Relay cursor connection over workspace backlog tasks, ordered \
             newest-first by (createdAt, taskId) with identity-anchored keyset \
             cursors; totalCount reflects this backlog snapshot."
          ~name:"tasksConnection" ~codec:task_key_codec
          ~key_of:(fun (t : Masc_domain.task) -> (t.created_at, t.id))
          ~map_node:Fun.id ~conn_typ:task_connection_typ
          ~items:(fun (s : tasks_snapshot) ->
            sort_tasks_for_connection s.ts_tasks)
      ]

let tasks_backlog_unavailable_typ =
  Schema.obj "TasksBacklogUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> detail)
      ]

let tasks_result_typ : (ctx, [ `TasksResult ]) Schema.abstract_typ =
  Schema.union "TasksResult"

let tasks_as_snapshot = Schema.add_type tasks_result_typ tasks_snapshot_typ

let tasks_as_backlog_unavailable =
  Schema.add_type tasks_result_typ tasks_backlog_unavailable_typ

(* ------------------------------------------------------------------------- *)
(* Open pull requests of the registered repositories                         *)
(* ------------------------------------------------------------------------- *)

let pull_check_state_name = function
  | Repository_pulls.Checks_passing -> "PASSING"
  | Repository_pulls.Checks_failing -> "FAILING"
  | Repository_pulls.Checks_running -> "RUNNING"
  | Repository_pulls.Checks_none -> "NONE"

let pull_check_state_typ =
  Schema.enum "PullCheckState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pull_check_state_name v) ~value:v)
         [ Repository_pulls.Checks_passing
         ; Repository_pulls.Checks_failing
         ; Repository_pulls.Checks_running
         ; Repository_pulls.Checks_none
         ])

let pull_review_state_name = function
  | Repository_pulls.Review_approved -> "APPROVED"
  | Repository_pulls.Review_changes_requested -> "CHANGES_REQUESTED"
  | Repository_pulls.Review_waiting -> "WAITING"
  | Repository_pulls.Review_none -> "NONE"

let pull_review_state_typ =
  Schema.enum "PullReviewState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pull_review_state_name v) ~value:v)
         [ Repository_pulls.Review_approved
         ; Repository_pulls.Review_changes_requested
         ; Repository_pulls.Review_waiting
         ; Repository_pulls.Review_none
         ])

let pull_mergeable_name = function
  | Repository_pulls.Mergeable -> "MERGEABLE"
  | Repository_pulls.Conflicting -> "CONFLICTING"
  | Repository_pulls.Mergeable_unknown -> "UNKNOWN"

let pull_mergeable_typ =
  Schema.enum "PullMergeable"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pull_mergeable_name v) ~value:v)
         [ Repository_pulls.Mergeable
         ; Repository_pulls.Conflicting
         ; Repository_pulls.Mergeable_unknown
         ])

let pull_head_review_name = function
  | Repository_pulls.Reviewed_on_head -> "REVIEWED_ON_HEAD"
  | Repository_pulls.Not_reviewed_on_head -> "NOT_REVIEWED_ON_HEAD"
  | Repository_pulls.Review_history_incomplete -> "REVIEW_HISTORY_INCOMPLETE"
  | Repository_pulls.Head_review_unknown -> "UNKNOWN"

let pull_head_review_typ =
  Schema.enum "PullHeadReview"
    ~doc:
      "Whether some account's last review sits on the pull request's head \
       commit. Who wrote the review and what it said do not count."
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pull_head_review_name v) ~value:v)
         [ Repository_pulls.Reviewed_on_head
         ; Repository_pulls.Not_reviewed_on_head
         ; Repository_pulls.Review_history_incomplete
         ; Repository_pulls.Head_review_unknown
         ])

let pulls_token_file_error_name = function
  | Runtime_api_key_file.Relative_path -> "RELATIVE_PATH"
  | Runtime_api_key_file.Not_an_owned_regular_file -> "NOT_AN_OWNED_REGULAR_FILE"
  | Runtime_api_key_file.Missing -> "MISSING"
  | Runtime_api_key_file.Not_private -> "NOT_PRIVATE"
  | Runtime_api_key_file.Empty -> "EMPTY"
  | Runtime_api_key_file.Control_character -> "CONTROL_CHARACTER"
  | Runtime_api_key_file.Json_document -> "JSON_DOCUMENT"

let pulls_token_file_error_typ =
  Schema.enum "PullsTokenFileError"
    ~doc:
      "The check that the declared GitHub token file failed. Neither the \
       path nor the content is carried."
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pulls_token_file_error_name v) ~value:v)
         [ Runtime_api_key_file.Relative_path
         ; Runtime_api_key_file.Not_an_owned_regular_file
         ; Runtime_api_key_file.Missing
         ; Runtime_api_key_file.Not_private
         ; Runtime_api_key_file.Empty
         ; Runtime_api_key_file.Control_character
         ; Runtime_api_key_file.Json_document
         ])

(* A pull request with the Keeper whose name is the author of its newest
   single-parent commit. [None] for a pull request no Keeper authored and
   while the Keeper list is unread. *)
type pull_request_view = {
  prq_pull : Repository_pulls.pull_request;
  prq_keeper : string option;
}

let pull_request_typ =
  Schema.obj "PullRequest"
    ~fields:
      [ Schema.field "repoSlug"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.repo_slug)
      ; Schema.field "number"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.number)
      ; Schema.field "draft"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.draft)
      ; Schema.field "checks"
          ~typ:(Schema.non_null pull_check_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.checks)
      ; Schema.field "review"
          ~typ:(Schema.non_null pull_review_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.review)
      ; Schema.field "mergeable"
          ~typ:(Schema.non_null pull_mergeable_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.mergeable)
      ; Schema.field "author" ~typ:Schema.string
          ~args:Arg.[]
          ~doc:
            "The git author name of the newest single-parent commit of the \
             pull request. For display, not an identity."
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.author)
      ; Schema.field "keeper" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) -> v.prq_keeper)
      ; Schema.field "title" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.title)
      ; Schema.field "headOid" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.head_oid)
      ; Schema.field "headReview"
          ~typ:(Schema.non_null pull_head_review_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            Repository_pulls.head_review_of v.prq_pull)
      ]

(* Why GitHub gave no pull request list for a repository. *)
let pulls_failure_typ : (ctx, [ `PullsFailure ]) Schema.abstract_typ =
  Schema.union "PullsFailure"

let pulls_failure_as_not_visible =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsRepositoryNotVisible"
       ~doc:
         "The reader's account cannot see the repository, or the remote no \
          longer exists."
       ~fields:
         [ Schema.field "notVisible"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_failure_as_token_rejected =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsTokenRejected"
       ~doc:"GitHub answered 401 for the token."
       ~fields:
         [ Schema.field "rejected"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_failure_as_rate_limited =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsRateLimited"
       ~fields:
         [ Schema.field "resetAt" ~typ:Schema.float
             ~args:Arg.[]
             ~doc:
               "The unix time GitHub said to wait until. Absent when GitHub \
                sent no reset header."
             ~resolve:(fun _ (reset_at : float option) -> reset_at)
         ])

let pulls_failure_as_forbidden =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsForbidden"
       ~doc:"403 with neither an exhausted rate limit nor retry-after."
       ~fields:
         [ Schema.field "status"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~resolve:(fun _ (status : int) -> status)
         ])

let pulls_failure_as_http_status =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsHttpStatus"
       ~fields:
         [ Schema.field "status"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~resolve:(fun _ (status : int) -> status)
         ])

let pulls_failure_as_graphql_errors =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsGraphqlErrors"
       ~fields:
         [ Schema.field "messages"
             ~typ:
               (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
             ~args:Arg.[]
             ~resolve:(fun _ (messages : string list) -> messages)
         ])

let pulls_failure_as_transport_failed =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsTransportFailed"
       ~fields:
         [ Schema.field "message"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (message : string) -> message)
         ])

let pulls_failure_as_response_unreadable =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsResponseUnreadable"
       ~doc:"The body was not the GraphQL shape the reader asks for."
       ~fields:
         [ Schema.field "message"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (message : string) -> message)
         ])

let pulls_failure_value = function
  | Repository_pulls.Repository_not_visible -> pulls_failure_as_not_visible ()
  | Repository_pulls.Token_rejected -> pulls_failure_as_token_rejected ()
  | Repository_pulls.Rate_limited { reset_at } ->
      pulls_failure_as_rate_limited reset_at
  | Repository_pulls.Forbidden { status } -> pulls_failure_as_forbidden status
  | Repository_pulls.Http_status { status } ->
      pulls_failure_as_http_status status
  | Repository_pulls.Graphql_errors { messages } ->
      pulls_failure_as_graphql_errors messages
  | Repository_pulls.Transport_failed message ->
      pulls_failure_as_transport_failed message
  | Repository_pulls.Response_unreadable message ->
      pulls_failure_as_response_unreadable message

let pulls_failure_union_typ = Schema.non_null pulls_failure_typ

type pulls_read_view = {
  prd_observed_at : float;
  prd_pulls : pull_request_view list;
  prd_undecodable : int;
}

type pulls_failed_view = {
  pfd_observed_at : float;
  pfd_failure : Repository_pulls.failure;
}

(* What the reader last found for one repository. *)
let repository_pulls_state_typ :
    (ctx, [ `RepositoryPullsState ]) Schema.abstract_typ =
  Schema.union "RepositoryPullsState"

let pulls_state_as_not_read =
  Schema.add_type repository_pulls_state_typ
    (Schema.obj "PullsNotRead"
       ~doc:"Not read since this server started."
       ~fields:
         [ Schema.field "notRead"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_state_as_not_github =
  Schema.add_type repository_pulls_state_typ
    (Schema.obj "PullsNotGithub"
       ~doc:"The remote is not on the configured GitHub host, so it is not read."
       ~fields:
         [ Schema.field "notGithub"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_state_as_read =
  Schema.add_type repository_pulls_state_typ
    (Schema.obj "PullsRead"
       ~fields:
         [ Schema.field "observedAt"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ (r : pulls_read_view) -> r.prd_observed_at)
         ; Schema.field "pulls"
             ~typ:
               (Schema.non_null
                  (Schema.list (Schema.non_null pull_request_typ)))
             ~args:Arg.[]
             ~resolve:(fun _ (r : pulls_read_view) -> r.prd_pulls)
         ; Schema.field "undecodable"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~doc:
               "Pull request rows carrying a value this build does not know. \
                They are counted, never folded into a known state."
             ~resolve:(fun _ (r : pulls_read_view) -> r.prd_undecodable)
         ])

let pulls_state_as_failed =
  Schema.add_type repository_pulls_state_typ
    (Schema.obj "PullsFailed"
       ~fields:
         [ Schema.field "observedAt"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ (f : pulls_failed_view) -> f.pfd_observed_at)
         ; Schema.field "failure"
             ~typ:pulls_failure_union_typ
             ~args:Arg.[]
             ~resolve:(fun _ (f : pulls_failed_view) ->
               pulls_failure_value f.pfd_failure)
         ])

let pull_keeper (keepers : Repository_pulls.keeper_names)
    (pull : Repository_pulls.pull_request) : string option =
  match keepers with
  | Repository_pulls.Keepers_listed names ->
      Repository_pulls.keeper_of_author ~keepers:names pull
  | Repository_pulls.Keepers_not_listed
  | Repository_pulls.Keepers_list_failed _ ->
      None

let pulls_state_value (keepers : Repository_pulls.keeper_names) = function
  | Repository_pulls.Pulls_not_read -> pulls_state_as_not_read ()
  | Repository_pulls.Pulls_not_github -> pulls_state_as_not_github ()
  | Repository_pulls.Pulls_read { observed_at; pulls; undecodable } ->
      pulls_state_as_read
        {
          prd_observed_at = observed_at;
          prd_pulls =
            List.map
              (fun pull ->
                { prq_pull = pull; prq_keeper = pull_keeper keepers pull })
              pulls;
          prd_undecodable = undecodable;
        }
  | Repository_pulls.Pulls_failed { observed_at; failure } ->
      pulls_state_as_failed
        { pfd_observed_at = observed_at; pfd_failure = failure }

type repository_pulls_entry_view = {
  rpe_keepers : Repository_pulls.keeper_names;
  rpe_entry : Repository_pulls.repository_entry;
}

let repository_pulls_entry_typ =
  Schema.obj "RepositoryPullsEntry"
    ~fields:
      [ Schema.field "repositoryId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : repository_pulls_entry_view) ->
            e.rpe_entry.Repository_pulls.repository_id)
      ; Schema.field "url"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : repository_pulls_entry_view) ->
            e.rpe_entry.Repository_pulls.url)
      ; Schema.field "slug" ~typ:Schema.string
          ~args:Arg.[]
          ~doc:"owner/repo when the remote is on the configured host."
          ~resolve:(fun _ (e : repository_pulls_entry_view) ->
            e.rpe_entry.Repository_pulls.slug)
      ; Schema.field "pulls"
          ~typ:(Schema.non_null repository_pulls_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : repository_pulls_entry_view) ->
            pulls_state_value e.rpe_keepers e.rpe_entry.Repository_pulls.pulls)
      ]

(* Whether the server can read GitHub at all. *)
let pulls_reader_typ : (ctx, [ `PullsReader ]) Schema.abstract_typ =
  Schema.union "PullsReader"

let pulls_reader_as_not_declared =
  Schema.add_type pulls_reader_typ
    (Schema.obj "PullsReaderNotDeclared"
       ~doc:"runtime.toml declares no github_token_file."
       ~fields:
         [ Schema.field "notDeclared"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_reader_as_declaration_invalid =
  Schema.add_type pulls_reader_typ
    (Schema.obj "PullsReaderDeclarationInvalid"
       ~fields:
         [ Schema.field "reason"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (reason : string) -> reason)
         ])

let pulls_reader_as_token_unreadable =
  Schema.add_type pulls_reader_typ
    (Schema.obj "PullsReaderTokenUnreadable"
       ~fields:
         [ Schema.field "error"
             ~typ:(Schema.non_null pulls_token_file_error_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (error : Runtime_api_key_file.file_error) -> error)
         ])

let pulls_reader_as_ready =
  Schema.add_type pulls_reader_typ
    (Schema.obj "PullsReaderReady"
       ~fields:
         [ Schema.field "ready"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_reader_value = function
  | Repository_pulls.Reader_not_declared -> pulls_reader_as_not_declared ()
  | Repository_pulls.Reader_declaration_invalid reason ->
      pulls_reader_as_declaration_invalid reason
  | Repository_pulls.Reader_token_unreadable error ->
      pulls_reader_as_token_unreadable error
  | Repository_pulls.Reader_ready -> pulls_reader_as_ready ()

(* Whether the server could match pull request authors to Keepers.
   Matches [Repository_pulls.keeper_names_to_yojson]: [Keepers_listed] carries
   no raw Keeper name list so unshared Person Keeper names stay private. *)
let pulls_keepers_typ : (ctx, [ `PullsKeepers ]) Schema.abstract_typ =
  Schema.union "PullsKeepers"

let pulls_keepers_as_not_listed =
  Schema.add_type pulls_keepers_typ
    (Schema.obj "PullsKeepersNotListed"
       ~fields:
         [ Schema.field "notListed"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_keepers_as_listed =
  Schema.add_type pulls_keepers_typ
    (Schema.obj "PullsKeepersListed"
       ~fields:
         [ Schema.field "listed"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_keepers_as_list_failed =
  Schema.add_type pulls_keepers_typ
    (Schema.obj "PullsKeepersListFailed"
       ~fields:
         [ Schema.field "reason"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (reason : string) -> reason)
         ])

let pulls_keepers_value = function
  | Repository_pulls.Keepers_not_listed -> pulls_keepers_as_not_listed ()
  | Repository_pulls.Keepers_listed _ -> pulls_keepers_as_listed ()
  | Repository_pulls.Keepers_list_failed reason ->
      pulls_keepers_as_list_failed reason

let repository_pulls_typ =
  Schema.obj "RepositoryPulls"
    ~doc:
      "The server's latest reading of the open pull requests of the \
       registered GitHub repositories. Nothing is persisted: a restart \
       starts unread and the next refresh replaces it."
    ~fields:
      [ Schema.field "reader"
          ~typ:(Schema.non_null pulls_reader_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Repository_pulls.snapshot) ->
            pulls_reader_value s.Repository_pulls.reader)
      ; Schema.field "repositoriesError" ~typ:Schema.string
          ~args:Arg.[]
          ~doc:
            "The rows are from an earlier refresh, and why: the registered \
             repository list could not be read, or the refresh raised."
          ~resolve:(fun _ (s : Repository_pulls.snapshot) ->
            s.Repository_pulls.repositories_error)
      ; Schema.field "repositories"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null repository_pulls_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Repository_pulls.snapshot) ->
            List.map
              (fun entry ->
                {
                  rpe_keepers = s.Repository_pulls.keepers;
                  rpe_entry = entry;
                })
              s.Repository_pulls.repositories)
      ; Schema.field "keepers"
          ~typ:(Schema.non_null pulls_keepers_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Repository_pulls.snapshot) ->
            pulls_keepers_value s.Repository_pulls.keepers)
      ]

let goal_verification_scan_skipped_typ =
  Schema.obj "GoalVerificationScanSkipped"
    ~fields:
      [ Schema.field "runId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_scan_skipped_view) ->
            s.gvs_run_id)
      ; Schema.field "startedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_scan_skipped_view) ->
            s.gvs_started_at)
      ; Schema.field "unavailable"
          ~typ:(Schema.non_null goal_store_unavailable_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_scan_skipped_view) ->
            s.gvs_unavailable)
      ]

let goal_verification_row_typ :
    (ctx, [ `GoalVerificationRow ]) Schema.abstract_typ =
  Schema.union "GoalVerificationRow"

let gvr_row_as_review_run =
  Schema.add_type goal_verification_row_typ goal_verification_review_run_typ

let gvr_row_as_scan_skipped =
  Schema.add_type goal_verification_row_typ goal_verification_scan_skipped_typ

let wrap_goal_verification_row = function
  | Goal_verification_run_registry.Review run -> gvr_row_as_review_run run
  | Goal_verification_run_registry.Scan_skipped
      { run_id; started_at; unavailable } ->
      gvr_row_as_scan_skipped
        {
          gvs_run_id = run_id;
          gvs_started_at = started_at;
          gvs_unavailable = unavailable;
        }

let goal_verification_row_key_codec =
  make_timed_id_key_codec ~prefix:"GoalVerificationRow"

let goal_verification_row_key = function
  | Goal_verification_run_registry.Review run -> (run.started_at, run.run_id)
  | Goal_verification_run_registry.Scan_skipped { run_id; started_at; _ } ->
      (started_at, run_id)

let goal_verification_row_connection_typ =
  make_connection_typ ~prefix:"GoalVerificationRow"
    ~total_count_doc:
      "Count of goal verification rows retained in this snapshot window \
       (bounded by per-kind registry retention, not an unbounded historical \
       total)."
    goal_verification_row_typ

let goal_verification_runs_snapshot_typ =
  Schema.obj "GoalVerificationRunsSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_runs_snapshot) ->
            s.gvr_generated_at)
      ; Schema.field "rows"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null goal_verification_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_runs_snapshot) ->
            List.map wrap_goal_verification_row s.gvr_rows)
      ; keyset_connection_field
          ~doc:
            "Relay cursor connection over goal verification rows retained in \
             this snapshot window, ordered newest-first with identity-anchored \
             keyset cursors; totalCount reflects the retained snapshot window."
          ~name:"rowsConnection" ~codec:goal_verification_row_key_codec
          ~key_of:goal_verification_row_key
          ~map_node:wrap_goal_verification_row
          ~conn_typ:goal_verification_row_connection_typ
          ~items:(fun (s : goal_verification_runs_snapshot) -> s.gvr_rows)
      ]

let lane_run_key_codec = make_timed_id_key_codec ~prefix:"laneRun"

let lane_run_kind_typ =
  Schema.enum "LaneRunKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii
                (Retained_lane_runs.run_kind_label v))
             ~value:v)
         Retained_lane_runs.all_of_run_kind)

let lane_run_kind_arg_typ =
  Arg.enum "LaneRunKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii
                (Retained_lane_runs.run_kind_label v))
             ~value:v)
         Retained_lane_runs.all_of_run_kind)

let lane_run_status_filter_arg_typ =
  Arg.enum "LaneRunStatusFilter"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii
                (Retained_lane_runs.status_filter_label v))
             ~value:v)
         Retained_lane_runs.all_of_status_filter)

let lane_run_status_typ =
  Schema.enum "LaneRunStatus"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii (Lane_run_status.label v))
             ~value:v)
         Lane_run_status.all)

let lane_run_failure_typ =
  Schema.obj "LaneRunFailure"
    ~fields:
      [ Schema.field "code"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Lane_run_status.failure) ->
            f.Lane_run_status.code)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Lane_run_status.failure) ->
            f.Lane_run_status.detail)
      ]

let lane_run_completion_origin_typ =
  Schema.enum "LaneRunCompletionOrigin"
    ~values:
      [ Schema.enum_value "PRODUCER" ~value:Exact_lane_run_registry.Producer
      ; Schema.enum_value "RESTART_REPLAY"
          ~value:Exact_lane_run_registry.Restart_replay
      ]

let lane_run_intended_status_typ =
  Schema.enum "LaneRunIntendedStatus"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii
                (Retained_lane_runs.intended_status_label v))
             ~value:v)
         Retained_lane_runs.all_of_intended_status)

let lane_run_persistence_state_typ =
  Schema.enum "LaneRunPersistenceState"
    ~values:
      [ Schema.enum_value "NOT_PERSISTED"
          ~value:Exact_lane_run_registry.Not_persisted
      ; Schema.enum_value "DURABILITY_UNKNOWN"
          ~value:Exact_lane_run_registry.Durability_unknown
      ]

let lane_run_usage_typ =
  Schema.obj "LaneRunUsage"
    ~fields:
      [ Schema.field "inputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) -> u.input_tokens)
      ; Schema.field "outputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) -> u.output_tokens)
      ; Schema.field "cacheCreationInputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) ->
            u.cache_creation_input_tokens)
      ; Schema.field "cacheReadInputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) ->
            u.cache_read_input_tokens)
      ; Schema.field "costUsd"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) -> u.cost_usd)
      ]

let lane_run_persistence_failure_typ =
  Schema.obj "LaneRunPersistenceFailure"
    ~fields:
      [ Schema.field "intendedStatus"
          ~typ:(Schema.non_null lane_run_intended_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (pf : Retained_lane_runs.persistence_failure) ->
            pf.intended_status)
      ; Schema.field "intendedFailure"
          ~typ:lane_run_failure_typ
          ~args:Arg.[]
          ~resolve:(fun _ (pf : Retained_lane_runs.persistence_failure) ->
            pf.intended_failure)
      ; Schema.field "error"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (pf : Retained_lane_runs.persistence_failure) ->
            pf.error)
      ; Schema.field "state"
          ~typ:(Schema.non_null lane_run_persistence_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (pf : Retained_lane_runs.persistence_failure) ->
            pf.state)
      ]

type lane_run_slot_observation_state =
  | Lrso_unobserved
  | Lrso_unavailable
  | Lrso_available
[@@deriving enumerate]

let lane_run_slot_observation_state_name = function
  | Lrso_unobserved -> "UNOBSERVED"
  | Lrso_unavailable -> "UNAVAILABLE"
  | Lrso_available -> "AVAILABLE"

let lane_run_slot_observation_state_typ =
  Schema.enum "LaneRunSlotObservationState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (lane_run_slot_observation_state_name v) ~value:v)
         all_of_lane_run_slot_observation_state)

let lane_run_slot_observations_typ =
  Schema.obj "LaneRunSlotObservations"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null lane_run_slot_observation_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _
              (obs : (Exact_lane_slot_observation.t list, string) result option) ->
            match obs with
            | None -> Lrso_unobserved
            | Some (Error _) -> Lrso_unavailable
            | Some (Ok _) -> Lrso_available)
      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _
              (obs : (Exact_lane_slot_observation.t list, string) result option) ->
            match obs with
            | Some (Error detail) -> Some detail
            | None | Some (Ok _) -> None)
      ; Schema.field "observationsJson"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _
              (obs : (Exact_lane_slot_observation.t list, string) result option) ->
            match obs with
            | Some (Ok values) ->
                Some
                  (Yojson.Safe.to_string
                     (Exact_lane_run_registry.slot_observations_to_json values))
            | None | Some (Error _) -> None)
      ]

let lane_run_typ =
  Schema.obj "LaneRun"
    ~doc:
      "One run retained by the exact output, Task verification or Goal \
       verification registry. failure is set exactly when an exact output run \
       FAILED."
    ~fields:
      [ Schema.field "runId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.run_id)
      ; Schema.field "runKind"
          ~typ:(Schema.non_null lane_run_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.run_kind)
      ; Schema.field "lane"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.lane)
      ; Schema.field "subjectId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.subject_id)
      ; Schema.field "status"
          ~typ:(Schema.non_null lane_run_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.status)
      ; Schema.field "failure"
          ~typ:lane_run_failure_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.failure)
      ; Schema.field "startedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.started_at)
      ; Schema.field "actor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.actor)
      ; Schema.field "cursor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            Graphql_relay_connection.encode_key_cursor lane_run_key_codec
              (r.Retained_lane_runs.started_at, r.Retained_lane_runs.run_id))
      ; Schema.field "elapsedSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.elapsed_s)
      ; Schema.field "selectedSlot"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.selected_slot)
      ; Schema.field "completionOrigin"
          ~typ:lane_run_completion_origin_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.completion_origin)
      ; Schema.field "usage"
          ~typ:lane_run_usage_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.usage)
      ; Schema.field "persistenceFailure"
          ~typ:lane_run_persistence_failure_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.persistence_failure)
      ; Schema.field "slotObservations"
          ~typ:lane_run_slot_observations_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.slot_observations)
      ]

type lane_run_page_view =
  { lrp_runs : Retained_lane_runs.row list
  ; lrp_total : int
  ; lrp_has_more : bool
  ; lrp_next_cursor : string option
  ; lrp_generated_at : string
  }

let lane_run_page_typ =
  Schema.obj "LaneRunPage"
    ~fields:
      [ Schema.field "runs"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null lane_run_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_runs)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> List.length p.lrp_runs)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_total)
      ; Schema.field "hasMore"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_has_more)
      ; Schema.field "nextCursor"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_next_cursor)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_generated_at)
      ]

type lane_run_payload_availability_state =
  | Lrpa_available
  | Lrpa_not_loaded
  | Lrpa_unavailable
[@@deriving enumerate]

let lane_run_payload_availability_state_name = function
  | Lrpa_available -> "AVAILABLE"
  | Lrpa_not_loaded -> "NOT_LOADED"
  | Lrpa_unavailable -> "UNAVAILABLE"

let lane_run_payload_availability_state_typ =
  Schema.enum "LaneRunPayloadAvailabilityState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (lane_run_payload_availability_state_name v)
             ~value:v)
         all_of_lane_run_payload_availability_state)

type lane_run_payload_error_code =
  | Lrpe_source_unavailable
  | Lrpe_missing_registration
  | Lrpe_missing_completion
  | Lrpe_invalid_payload
  | Lrpe_snapshot_changed
[@@deriving enumerate]

let lane_run_payload_error_code_name = function
  | Lrpe_source_unavailable -> "SOURCE_UNAVAILABLE"
  | Lrpe_missing_registration -> "MISSING_REGISTRATION"
  | Lrpe_missing_completion -> "MISSING_COMPLETION"
  | Lrpe_invalid_payload -> "INVALID_PAYLOAD"
  | Lrpe_snapshot_changed -> "SNAPSHOT_CHANGED"

let lane_run_payload_error_code_of :
    Exact_lane_run_registry.payload_read_error -> lane_run_payload_error_code =
  function
  | Source_unavailable _ -> Lrpe_source_unavailable
  | Missing_registration -> Lrpe_missing_registration
  | Missing_completion -> Lrpe_missing_completion
  | Invalid_payload _ -> Lrpe_invalid_payload
  | Snapshot_changed -> Lrpe_snapshot_changed

let lane_run_payload_error_code_typ =
  Schema.enum "LaneRunPayloadErrorCode"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (lane_run_payload_error_code_name v) ~value:v)
         all_of_lane_run_payload_error_code)

let lane_run_payload_error_typ =
  Schema.obj "LaneRunPayloadError"
    ~fields:
      [ Schema.field "code"
          ~typ:(Schema.non_null lane_run_payload_error_code_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (err : Exact_lane_run_registry.payload_read_error) ->
            lane_run_payload_error_code_of err)
      ; Schema.field "message"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (err : Exact_lane_run_registry.payload_read_error) ->
            Exact_lane_run_registry.payload_read_error_to_string err)
      ]

let lane_run_payload_availability_typ =
  Schema.obj "LaneRunPayloadAvailability"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null lane_run_payload_availability_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Exact_lane_run_registry.payload_availability) ->
            match a with
            | Available -> Lrpa_available
            | Not_loaded -> Lrpa_not_loaded
            | Unavailable _ -> Lrpa_unavailable)
      ; Schema.field "error"
          ~typ:lane_run_payload_error_typ
          ~args:Arg.[]
          ~resolve:(fun _ (a : Exact_lane_run_registry.payload_availability) ->
            match a with
            | Unavailable err -> Some err
            | Available | Not_loaded -> None)
      ]

let lane_run_skill_evidence_state_typ =
  Schema.enum "LaneRunSkillEvidenceState"
    ~values:[ Schema.enum_value "NO_KEEPER_SKILLS" ~value:() ]

type lane_run_detail_found =
  { lrdf_generated_at : string
  ; lrdf_run : Retained_lane_runs.row
  ; lrdf_payload : Retained_lane_runs.payload
  }

let lane_run_detail_found_typ =
  Schema.obj "LaneRunDetailFound"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) -> d.lrdf_generated_at)
      ; Schema.field "run"
          ~typ:(Schema.non_null lane_run_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) -> d.lrdf_run)
      ; Schema.field "inputJson"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) ->
            Yojson.Safe.to_string d.lrdf_payload.input_json)
      ; Schema.field "outputJson"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) ->
            Option.map Yojson.Safe.to_string d.lrdf_payload.output_json)
      ; Schema.field "inputAvailability"
          ~typ:(Schema.non_null lane_run_payload_availability_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) ->
            d.lrdf_payload.input_availability)
      ; Schema.field "outputAvailability"
          ~typ:lane_run_payload_availability_typ
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) ->
            d.lrdf_payload.output_availability)
      ; Schema.field "skillEvidenceState"
          ~typ:(Schema.non_null lane_run_skill_evidence_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : lane_run_detail_found) -> ())
      ]

let lane_run_detail_not_found_typ =
  Schema.obj "LaneRunDetailNotFound"
    ~fields:
      [ Schema.field "runId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (run_id : string) -> run_id)
      ]

let lane_run_detail_ambiguous_typ =
  Schema.obj "LaneRunDetailAmbiguous"
    ~fields:
      [ Schema.field "runId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((run_id, _reason) : string * string) -> run_id)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_run_id, reason) : string * string) -> reason)
      ]

let lane_run_detail_result_typ :
    (ctx, [ `LaneRunDetailResult ]) Schema.abstract_typ =
  Schema.union "LaneRunDetailResult"

let lane_run_detail_as_found =
  Schema.add_type lane_run_detail_result_typ lane_run_detail_found_typ

let lane_run_detail_as_not_found =
  Schema.add_type lane_run_detail_result_typ lane_run_detail_not_found_typ

let lane_run_detail_as_ambiguous =
  Schema.add_type lane_run_detail_result_typ lane_run_detail_ambiguous_typ

(* A list and its page aliases must filter the same rows. Share the verifier
   snapshots with their own top-level queries, including the skipped-scan rule. *)
let load_lane_runs_memoized (live : live_ctx) =
  memoize "lane_runs" live.lane_runs_cache (fun () ->
      let mlr_exact_runs =
        Exact_lane_run_registry.list_runs (Exact_lane_run_registry.global ())
      in
      let mlr_verification_runs = (load_verification_runs_memoized live).mvr_runs in
      let mlr_goal_verification_runs =
        (load_goal_verification_runs_memoized live).mgvr_rows
        |> List.filter_map (function
          | Goal_verification_run_registry.Review run -> Some run
          | Goal_verification_run_registry.Scan_skipped _ -> None)
      in
      { mlr_generated_at = Masc_domain.now_iso ()
      ; mlr_exact_runs
      ; mlr_verification_runs
      ; mlr_goal_verification_runs
      ; mlr_details = Hashtbl.create 4
      })

let lookup_lane_run snapshot ~run_id =
  let open Retained_lane_runs in
  match Hashtbl.find_opt snapshot.mlr_details run_id with
  | Some detail -> detail
  | None ->
      let detail =
        match
          lookup_with ~run_id ~exact_runs:snapshot.mlr_exact_runs
            ~verification_runs:snapshot.mlr_verification_runs
            ~goal_verification_runs:snapshot.mlr_goal_verification_runs
        with
        | Lookup_found (Exact_run summary as selected) ->
            (* Only the exact registry keeps payloads outside its projection.
               A completion or eviction between selection and this read must
               not attach another observation's result to the selected row. *)
            (match
               Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   Exact_lane_run_registry.get (Exact_lane_run_registry.global ()) ~run_id)
             with
             | Some loaded when row (Exact_run loaded) = row selected ->
                 Lookup_found (Exact_run loaded)
             | Some _ | None ->
                 let changed = Exact_lane_run_registry.Unavailable Snapshot_changed in
                 Lookup_found
                   (Exact_run
                      { summary with
                        input_availability = changed
                      ; output_availability =
                          Option.map (fun _ -> changed) summary.output_availability
                      }))
        | (Lookup_found (Task_verification_run _ | Goal_verification_run _)
          | Lookup_not_found | Lookup_ambiguous) as result -> result
      in
      Hashtbl.replace snapshot.mlr_details run_id detail;
      detail

let select_lane_runs_page live ~limit ~lane_id ~run_kind ~status ~cursor =
  let trim_non_blank text =
    let trimmed = String.trim text in
    if String.equal trimmed "" then None else Some trimmed
  in
  let limit =
    Option.value ~default:Retained_lane_runs.page_default limit
    |> max 1
    |> min Retained_lane_runs.page_max
  in
  let lane_res =
    match Option.bind lane_id trim_non_blank with
    | None -> Ok None
    | Some lane ->
        if Option.is_some (Lane_run_identity.of_id lane) then Ok (Some lane)
        else
          Error
            (Gql_field_error.Failed
               (Printf.sprintf "unknown standalone lane %S" lane))
  in
  let before_res =
    match Option.bind cursor trim_non_blank with
    | None -> Ok None
    | Some raw ->
        Graphql_relay_connection.decode_key_cursor lane_run_key_codec raw
        |> Result.map Option.some
        |> Result.map_error Gql_field_error.failed
  in
  match lane_res, before_res with
  | (Error _ as err), (Ok _ | Error _) | Ok _, (Error _ as err) -> err
  | Ok lane, Ok before ->
      let snapshot = load_lane_runs_memoized live in
      let page =
        Retained_lane_runs.select_page ~limit ~before ~lane ~run_kind ~status
          ~exact_runs:snapshot.mlr_exact_runs
          ~verification_runs:snapshot.mlr_verification_runs
          ~goal_verification_runs:snapshot.mlr_goal_verification_runs
      in
      let runs = List.map Retained_lane_runs.row page.runs in
      let next_cursor =
        if not page.has_more then None
        else
          match List.rev runs with
          | last :: _ ->
              Some
                (Graphql_relay_connection.encode_key_cursor lane_run_key_codec
                   (last.started_at, last.run_id))
          | [] -> None
      in
      Ok
        { lrp_runs = runs
        ; lrp_total = page.total
        ; lrp_has_more = page.has_more
        ; lrp_next_cursor = next_cursor
        ; lrp_generated_at = snapshot.mlr_generated_at
        }

(* ------------------------------------------------------------------------- *)
(* Runtime observables                                                       *)
(* ------------------------------------------------------------------------- *)

let runtime_observable_served_metric_names = Graphql_runtime_observables.metric_names

let runtime_observables_field =
  Graphql_runtime_observables.make_field ~read:(fun ctx ->
    match authorize_entry ctx ~parent:"Query" ~field:"runtimeObservables" with
    | Error msg -> Error msg
    | Ok _ ->
        let metrics =
          Otel_metric_store.snapshot_names runtime_observable_served_metric_names
        in
        (* NDT-OK: wall time determines only the displayed age. *)
        let now = Unix.gettimeofday () in
        let stores = Otel_runtime_observables.store_observations () in
        Ok (Graphql_runtime_observables.project ~now ~stores metrics))

let agent_status_typ =
  Schema.enum "AgentStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (graphql_agent_status_name v) ~value:v)
         all_of_graphql_agent_status)

let mcp_client_source_typ =
  Schema.enum "McpClientSource"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (graphql_mcp_client_source_name v) ~value:v)
         all_of_graphql_mcp_client_source)

(* Only an Agent_record carries session and observation timestamps of its own;
   Workspace_state holds workspace start time and Keeper_registry holds the read
   time, so both project null for sessionBoundAt and lastSeen. *)
let mcp_client_typ =
  Schema.obj (node_type_name Mcp_client_node)
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) ->
            encode_global_id Mcp_client_node a.name)
      ; Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) -> a.name)
      ; Schema.field "agentType"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) -> a.agent_type)
      ; Schema.field "keeperName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) ->
            Option.bind a.meta (fun m -> m.keeper_name))
      ; Schema.field "keeperId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) ->
            Option.bind a.meta (fun m -> m.keeper_id))
      ; Schema.field "status"
          ~typ:(Schema.non_null agent_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) ->
            graphql_agent_status_of a.status)
      ; Schema.field "source"
          ~typ:(Schema.non_null mcp_client_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_, (source : Workspace.agent_source)) ->
            graphql_mcp_client_source_of source)
      ; Schema.field "currentTask"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) -> a.current_task)
      ; Schema.field "sessionBoundAt"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), (source : Workspace.agent_source)) ->
            match source with
            | Workspace.Agent_record -> Some a.session_bound_at
            | Workspace.Workspace_state | Workspace.Keeper_registry -> None)
      ; Schema.field "lastSeen"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), (source : Workspace.agent_source)) ->
            match source with
            | Workspace.Agent_record -> Some a.last_seen
            | Workspace.Workspace_state | Workspace.Keeper_registry -> None)
      ; Schema.field "capabilities"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) -> a.capabilities)
      ; Schema.io_field "keeperGroup"
          ~typ:keeper_group_typ
          ~args:Arg.[]
          ~resolve:(fun info ((a : Masc_domain.agent), _) ->
            match
              authorize_entry info.ctx ~parent:"Node"
                ~field:(node_type_name Keeper_group_node)
            with
            | Error msg -> Error msg
            | Ok live ->
                (match consume_entity_edge_budget live 1 with
                 | Error msg -> Error msg
                 | Ok () ->
                     (match Option.bind a.meta (fun m -> m.keeper_name) with
                      | None -> Ok None
                      | Some keeper_name ->
                          let kg = load_keeper_groups_memoized live in
                          Ok (StringMap.find_opt keeper_name kg.mkg_by_keeper))))
      ]

let mcp_client_as_node = Schema.add_type node_typ mcp_client_typ

(* The repositories the workspace manages. [Repo_manager_types.Error] carries
   its reason, and [Schema.enum] takes only constructors without an argument, so
   the status is the word here and the reason is [errorMessage]. *)
type repository_status_word =
  | Repository_active
  | Repository_paused
  | Repository_cloning
  | Repository_error

let repository_status_word = function
  | Repo_manager_types.Active -> Repository_active
  | Repo_manager_types.Paused -> Repository_paused
  | Repo_manager_types.Cloning -> Repository_cloning
  | Repo_manager_types.Error _ -> Repository_error

let repository_status_word_name = function
  | Repository_active -> "ACTIVE"
  | Repository_paused -> "PAUSED"
  | Repository_cloning -> "CLONING"
  | Repository_error -> "ERROR"

let repository_status_typ =
  Schema.enum "RepositoryStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (repository_status_word_name v) ~value:v)
         [ Repository_active; Repository_paused; Repository_cloning;
           Repository_error ])

(* [local_path] is the persisted declaration and may be relative. Only the
   server knows the base path that resolves it, so the resolved path is read
   once with the row and clients do not repeat the resolution. *)
type repository_row = {
  repository : Repo_manager_types.repository;
  repository_resolved_local_path : string;
}

let repository_typ =
  Schema.obj "Repository"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository.id)
      ; Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository.name)
      ; Schema.field "url"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository.url)
      ; Schema.field "codebase"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            Agent_observation.canonical_url_of_remote r.repository.url)
      ; Schema.field "resolvedLocalPath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            r.repository_resolved_local_path)
      ; Schema.field "defaultBranch"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository.default_branch)
      ; Schema.field "status"
          ~typ:(Schema.non_null repository_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            repository_status_word r.repository.status)
      ; Schema.field "errorMessage"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            Repo_manager_types.status_error_message r.repository.status)
      ; Schema.field "keepers"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository.keepers)
      ; Schema.field "autoSync"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository.auto_sync)
      ; Schema.field "syncInterval"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository.sync_interval)
      ; Schema.field "updatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            Int64.to_float r.repository.updated_at)
      ; Schema.field "aliases"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository.aliases)
      ]

let mcp_clients_snapshot_typ =
  Schema.obj "McpClientsSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : mcp_clients_snapshot) -> s.mcp_generated_at)
      ; Schema.field "clients"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null mcp_client_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : mcp_clients_snapshot) -> s.mcp_clients)
      ; Schema.field "readFailures"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : mcp_clients_snapshot) -> s.mcp_read_failures)
      ]

(* One tool call a Keeper's turn is held at until an operator answers. The
   global id carries [approval_id], the id the answering POST takes, so a
   client that holds the id can refetch the wait while it is open. *)
let keeper_tool_approval_typ =
  Schema.obj (node_type_name Keeper_tool_approval_node)
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            encode_global_id Keeper_tool_approval_node p.approval_id)
      ; Schema.field "approvalId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.approval_id)
      ; Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.keeper_name)
      ; Schema.field "toolCallId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.tool_call_id)
      ; Schema.field "tool"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.tool_name)
      ; Schema.field "args"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) -> p.args)
      ; Schema.field "question"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.question)
      ; Schema.field "because"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.because)
      ; Schema.field "askedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.asked_at)
      ; Schema.field "timeoutSec"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.timeout_sec)
      ; Schema.field "pushedToOperator"
          ~doc:
            "Whether the server pushes this wait to the browsers of the \
             operator's Admin accounts; null when it cannot say whose Keeper \
             asks."
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            Result.to_option
              (Operator_wait_push.pushed
                 (Operator_wait_push.Keepers_wait p.keeper_name)))
      ]

let keeper_tool_approval_as_node =
  Schema.add_type node_typ keeper_tool_approval_typ

(* Why the late-approval journal cannot name the attempts whose outcome is
   unknown. A corrupt journal stays fenced until an operator moves it aside.
   An unreadable one clears when the medium is readable again. *)
type late_approval_unavailable_reason =
  | Laur_corrupt_journal
  | Laur_journal_unavailable
[@@deriving enumerate]

let late_approval_unavailable_reason_name = function
  | Laur_corrupt_journal -> "CORRUPT_JOURNAL"
  | Laur_journal_unavailable -> "JOURNAL_UNAVAILABLE"

(* One consumed late answer whose deliver row is missing, so nobody knows
   whether the Keeper's turn went on to run the tool. *)
let keeper_late_approval_attempt_typ =
  Schema.obj "KeeperLateApprovalAttempt"
    ~fields:
      [ Schema.field "consumeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.consume_id)
      ; Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.keeper_name)
      ; Schema.field "toolName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.tool_name)
      ; Schema.field "argsFingerprint"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.args_fingerprint)
      ; Schema.field "consumedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.consumed_at)
      ]

let keeper_late_approval_attempts_typ =
  Schema.obj "KeeperLateApprovalAttempts"
    ~fields:
      [ Schema.field "attempts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_late_approval_attempt_typ)))
          ~args:Arg.[]
          ~resolve:
            (fun _ (attempts : Keeper_late_approval.uncertain_attempt list) ->
              attempts)
      ]

let keeper_late_approval_unavailable_reason_typ =
  Schema.enum "KeeperLateApprovalUnavailableReason"
    ~values:
      (List.map
         (fun v ->
            Schema.enum_value (late_approval_unavailable_reason_name v) ~value:v)
         all_of_late_approval_unavailable_reason)

let keeper_late_approval_unavailable_typ =
  Schema.obj "KeeperLateApprovalUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null keeper_late_approval_unavailable_reason_typ)
          ~args:Arg.[]
          ~resolve:(fun _ reason -> reason)
      ]

let keeper_late_approval_result_typ :
    (ctx, [ `KeeperLateApprovalResult ]) Schema.abstract_typ =
  Schema.union "KeeperLateApprovalResult"

let late_approval_as_attempts =
  Schema.add_type keeper_late_approval_result_typ keeper_late_approval_attempts_typ

let late_approval_as_unavailable =
  Schema.add_type keeper_late_approval_result_typ
    keeper_late_approval_unavailable_typ

(* ------------------------------------------------------------------------- *)
(* Async request inventory                                                    *)
(*                                                                           *)
(* The requests this workspace has accepted and not yet settled, read from   *)
(* the durable active partition. A row says whether this process holds the  *)
(* worker; a disk record nobody holds is shown as such, never as running.    *)
(* ------------------------------------------------------------------------- *)

type async_worker_ownership = Keeper_msg_async.worker_ownership =
  | Runtime_owned
  | Disk_only_ownership_unknown
[@@deriving enumerate]

let async_worker_ownership_name = function
  | Runtime_owned -> "RUNTIME_OWNED"
  | Disk_only_ownership_unknown -> "DISK_ONLY_OWNERSHIP_UNKNOWN"

let async_worker_ownership_typ =
  Schema.enum "AsyncWorkerOwnership"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (async_worker_ownership_name v) ~value:v)
         all_of_async_worker_ownership)

type async_request_phase =
  | Arp_queued
  | Arp_running
[@@deriving enumerate]

let async_request_phase_name = function
  | Arp_queued -> "QUEUED"
  | Arp_running -> "RUNNING"

let async_request_phase_typ =
  Schema.enum "AsyncRequestPhase"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (async_request_phase_name v) ~value:v)
         all_of_async_request_phase)

(* Why the active partition cannot be listed. The first four are the ways the
   base path or caller is refused; the last two are the directory itself. *)
type async_inventory_failure =
  | Aif_invalid_base_path
  | Aif_invalid_caller
  | Aif_invalid_request_id
  | Aif_caller_mismatch
  | Aif_directory_rejected
  | Aif_directory_read_failed
[@@deriving enumerate]

let async_inventory_failure_name = function
  | Aif_invalid_base_path -> "INVALID_BASE_PATH"
  | Aif_invalid_caller -> "INVALID_CALLER"
  | Aif_invalid_request_id -> "INVALID_REQUEST_ID"
  | Aif_caller_mismatch -> "CALLER_MISMATCH"
  | Aif_directory_rejected -> "DIRECTORY_REJECTED"
  | Aif_directory_read_failed -> "DIRECTORY_READ_FAILED"

let async_inventory_failure_typ =
  Schema.enum "AsyncRequestsUnavailableKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (async_inventory_failure_name v) ~value:v)
         all_of_async_inventory_failure)

let async_inventory_failure_of = function
  | Keeper_msg_async.Inventory_access_rejected
      (Keeper_msg_async.Invalid_base_path { reason }) ->
      (Aif_invalid_base_path, Some reason)
  | Inventory_access_rejected Invalid_caller -> (Aif_invalid_caller, None)
  | Inventory_access_rejected Invalid_request_id ->
      (Aif_invalid_request_id, None)
  | Inventory_access_rejected Caller_mismatch -> (Aif_caller_mismatch, None)
  | Inventory_directory_rejected _ -> (Aif_directory_rejected, None)
  | Inventory_directory_read_failed { reason; _ } ->
      (Aif_directory_read_failed, Some reason)

let async_request_in_flight_typ =
  Schema.obj "AsyncRequestInFlight"
    ~fields:
      [ Schema.field "phase"
          ~typ:(Schema.non_null async_request_phase_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (phase : async_request_phase) -> phase)
      ]

let async_request_cancelling_typ =
  Schema.obj "AsyncRequestCancelling"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((reason, _) : string * string) -> reason)
      ; Schema.field "cancelledBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, cancelled_by) : string * string) -> cancelled_by)
      ]

let async_request_lost_typ =
  Schema.obj "AsyncRequestLost"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let async_request_cancelled_typ =
  Schema.obj "AsyncRequestCancelled"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((reason, _) : string * string) -> reason)
      ; Schema.field "cancelledBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, cancelled_by) : string * string) -> cancelled_by)
      ]

let async_request_persistence_failed_typ =
  Schema.obj "AsyncRequestPersistenceFailed"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

(* The result a finished worker handed back. [data] is the worker's own
   structured answer, whose shape belongs to the tool that ran, so it travels
   as JSON text. *)
type async_request_done = {
  ard_ok : bool;
  ard_body : string;
  ard_data : Yojson.Safe.t option;
}

let async_request_done_typ =
  Schema.obj "AsyncRequestDone"
    ~fields:
      [ Schema.field "ok"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (d : async_request_done) -> d.ard_ok)
      ; Schema.field "body"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : async_request_done) -> d.ard_body)
      ; Schema.field "dataJson"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (d : async_request_done) ->
            Option.map Yojson.Safe.to_string d.ard_data)
      ]

let async_request_status_typ :
    (ctx, [ `AsyncRequestStatus ]) Schema.abstract_typ =
  Schema.union "AsyncRequestStatus"

let async_status_as_in_flight =
  Schema.add_type async_request_status_typ async_request_in_flight_typ

let async_status_as_cancelling =
  Schema.add_type async_request_status_typ async_request_cancelling_typ

let async_status_as_lost =
  Schema.add_type async_request_status_typ async_request_lost_typ

let async_status_as_cancelled =
  Schema.add_type async_request_status_typ async_request_cancelled_typ

let async_status_as_persistence_failed =
  Schema.add_type async_request_status_typ async_request_persistence_failed_typ

let async_status_as_done =
  Schema.add_type async_request_status_typ async_request_done_typ

let wrap_async_request_status (status : Keeper_msg_async.request_status) =
  match status with
  | Queued -> async_status_as_in_flight Arp_queued
  | Running -> async_status_as_in_flight Arp_running
  | Cancelling { reason; cancelled_by } ->
      async_status_as_cancelling (reason, cancelled_by)
  | Lost { reason } -> async_status_as_lost reason
  | Cancelled { reason; cancelled_by } ->
      async_status_as_cancelled (reason, cancelled_by)
  | Persistence_failed { reason; _ } -> async_status_as_persistence_failed reason
  | Done { ok; body; data } ->
      async_status_as_done { ard_ok = ok; ard_body = body; ard_data = data }

type async_request_row = {
  ar_entry : Keeper_msg_async.entry;
  ar_ownership : async_worker_ownership;
  ar_now : float;
}

let async_request_typ =
  Schema.obj "AsyncRequest"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_entry.request_id)
      ; Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_entry.keeper_name)
      ; Schema.field "submittedBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_entry.submitted_by)
      ; Schema.field "status"
          ~typ:(Schema.non_null async_request_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) ->
            wrap_async_request_status r.ar_entry.status)
      ; Schema.field "workerOwnership"
          ~typ:(Schema.non_null async_worker_ownership_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_ownership)
      ; Schema.field "submittedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_entry.submitted_at)
      ; Schema.field "completedAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) -> r.ar_entry.completed_at)
      ; Schema.field "elapsedSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_request_row) ->
            match r.ar_entry.completed_at with
            | Some _ -> None
            | None -> Some (r.ar_now -. r.ar_entry.submitted_at))
      ]

type async_requests_ready = {
  arr_requests : async_request_row list;
  arr_record_errors : int;
}

let async_requests_ready_typ =
  Schema.obj "AsyncRequestsReady"
    ~fields:
      [ Schema.field "requests"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null async_request_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_requests_ready) -> r.arr_requests)
      ; Schema.field "recordErrors"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : async_requests_ready) -> r.arr_record_errors)
      ]

let async_requests_unavailable_typ =
  Schema.obj "AsyncRequestsUnavailable"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null async_inventory_failure_typ)
          ~args:Arg.[]
          ~resolve:(fun _ ((kind, _) : async_inventory_failure * string option) ->
            kind)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((_, reason) : async_inventory_failure * string option) ->
            reason)
      ]

let async_requests_observation_typ :
    (ctx, [ `AsyncRequestsObservation ]) Schema.abstract_typ =
  Schema.union "AsyncRequestsObservation"

let async_observation_as_ready =
  Schema.add_type async_requests_observation_typ async_requests_ready_typ

let async_observation_as_unavailable =
  Schema.add_type async_requests_observation_typ async_requests_unavailable_typ

(* The open waits the caller may read, oldest first. Each row is judged by the
   caller's per-Keeper read right. An entry point that supplied no judge fails
   the read: listing every Keeper's waits because nobody could judge them would
   show a person another person's Keeper. *)
let visible_keeper_tool_approvals (live : live_ctx) =
  match live.reads_keeper with
  | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
  | Some reads_keeper ->
      Ok
        (List.filter
           (fun (p : Keeper_tool_approval_registry.pending) ->
             reads_keeper p.keeper_name)
           (Keeper_tool_approval_registry.pending
              ~base_path:live.workspace_config.base_path
              (Keeper_tool_approval_registry.shared ())))

let find_keeper_tool_approval approval_id (live : live_ctx) =
  Result.map
    (List.find_opt (fun (p : Keeper_tool_approval_registry.pending) ->
         String.equal p.approval_id approval_id))
    (visible_keeper_tool_approvals live)

(* The per-Keeper approval stance. A Keeper no one has moved off [Auto] is not
   listed; [defaultMode] is the stance such a Keeper has. *)
let keeper_tool_approval_mode_name = function
  | Keeper_tool_approval_mode.Auto -> "AUTO"
  | Keeper_tool_approval_mode.Yolo -> "YOLO"

let keeper_tool_approval_mode_typ =
  Schema.enum "KeeperToolApprovalMode"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (keeper_tool_approval_mode_name v) ~value:v)
         [ Keeper_tool_approval_mode.Auto; Keeper_tool_approval_mode.Yolo ])

type keeper_tool_approval_modes_snapshot = {
  approval_modes_overrides : (string * Keeper_tool_approval_mode.mode) list;
  approval_modes_restore_error : string option;
}

let keeper_tool_approval_mode_override_typ =
  Schema.obj "KeeperToolApprovalModeOverride"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((keeper_name, _) : string * Keeper_tool_approval_mode.mode)
               -> keeper_name)
      ; Schema.field "mode"
          ~typ:(Schema.non_null keeper_tool_approval_mode_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((_, mode) : string * Keeper_tool_approval_mode.mode) ->
              mode)
      ]

(* [defaultMode] is the stance of a Keeper that is not in [overrides]:
   [Keeper_tool_approval_mode.resolve] answers [Auto] for it. *)
let keeper_tool_approval_modes_typ =
  Schema.obj "KeeperToolApprovalModes"
    ~fields:
      [ Schema.field "overrides"
          ~typ:
            (Schema.non_null
               (Schema.list
                  (Schema.non_null keeper_tool_approval_mode_override_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : keeper_tool_approval_modes_snapshot) ->
            s.approval_modes_overrides)
      ; Schema.field "defaultMode"
          ~typ:(Schema.non_null keeper_tool_approval_mode_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : keeper_tool_approval_modes_snapshot) ->
            Keeper_tool_approval_mode.Auto)
      ; Schema.field "restoreError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : keeper_tool_approval_modes_snapshot) ->
            s.approval_modes_restore_error)
      ]

(* The overrides the caller may read, in the order they were set. Each row is
   judged by the caller's per-Keeper read right; an entry point that supplied no
   judge fails the read, as [visible_keeper_tool_approvals] does. *)
let visible_keeper_tool_approval_modes (live : live_ctx) =
  match live.reads_keeper with
  | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
  | Some reads_keeper ->
      let store = Keeper_tool_approval_mode.shared () in
      Ok
        {
          approval_modes_overrides =
            List.filter
              (fun (keeper_name, _) -> reads_keeper keeper_name)
              (Keeper_tool_approval_mode.overrides store);
          approval_modes_restore_error =
            Keeper_tool_approval_mode.last_restore_error store;
        }

(* A hearth is a Board topic; the count is the posts of it the caller may read.
   The REST route answered a Service or a Player with 403, so the read keeps
   that refusal, and a caller without a Board reader gets an error instead of
   the Board read as anyone. *)
let board_hearth_typ =
  Schema.obj "BoardHearth"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((name, _) : string * int) -> name)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, count) : string * int) -> count)
      ]

let read_board_hearths (live : live_ctx) =
  if not (Auth_gate.is_human_member live.caller) then
    Error
      (Gql_field_error.Forbidden
         "member access requires an active workspace member")
  else
    match live.board_reader with
    | None -> Error (Gql_field_error.Failed "Board reader is not configured")
    | Some reader ->
        Ok
          (Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
               Board_dispatch.list_hearths ~reader ()))

let dashboard_cache_ready_state_typ =
  Schema.enum "DashboardCacheReadyState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (cache_ready_state_name v) ~value:v)
         Cache_stats_types.all_of_cache_ready_state)

let dashboard_cache_ready_entry_typ =
  Schema.obj "DashboardCacheReadyEntry"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (key, _, _, _) -> key)
      ; Schema.field "state"
          ~typ:(Schema.non_null dashboard_cache_ready_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_, state, _, _) -> state)
      ; Schema.field "ttlRemainingMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_, _, ttl_remaining_ms, _) -> ttl_remaining_ms)
      ; Schema.field "staleRemainingMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_, _, _, stale_remaining_ms) -> stale_remaining_ms)
      ]

let dashboard_cache_computing_entry_typ =
  Schema.obj "DashboardCacheComputingEntry"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (key, _, _) -> key)
      ; Schema.field "computingForMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_, computing_for_ms, _) -> computing_for_ms)
      ; Schema.field "hasStaleFallback"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (_, _, has_stale_fallback) -> has_stale_fallback)
      ]

let dashboard_cache_entry_typ :
    (ctx, [ `DashboardCacheEntry ]) Schema.abstract_typ =
  Schema.union "DashboardCacheEntry"

let cache_entry_as_ready =
  Schema.add_type dashboard_cache_entry_typ dashboard_cache_ready_entry_typ

let cache_entry_as_computing =
  Schema.add_type dashboard_cache_entry_typ dashboard_cache_computing_entry_typ

let wrap_cache_entry = function
  | Cache_ready_entry { key; state; ttl_remaining_ms; stale_remaining_ms } ->
      cache_entry_as_ready (key, state, ttl_remaining_ms, stale_remaining_ms)
  | Cache_computing_entry { key; computing_for_ms; has_stale_fallback } ->
      cache_entry_as_computing (key, computing_for_ms, has_stale_fallback)

let cache_entry_key = function
  | Cache_ready_entry { key; _ } -> key
  | Cache_computing_entry { key; _ } -> key

let dashboard_cache_entry_key_codec :
    string Graphql_relay_connection.key_codec =
  {
    prefix = "DashboardCacheEntry";
    encode_key = Fun.id;
    decode_key =
      (fun raw ->
        if String.length raw = 0 then
          Error "Empty DashboardCacheEntry cursor key"
        else Ok raw);
    equal_key = String.equal;
    compare_key = String.compare;
  }

let dashboard_cache_entry_connection_typ =
  make_connection_typ ~prefix:"DashboardCacheEntry"
    ~total_count_doc:
      "Count of cache entries in this snapshot's truncated detail window (at \
       most DashboardCacheStats.entriesTruncatedTo), not the full \
       DashboardCacheStats.entries store total."
    dashboard_cache_entry_typ

(* ------------------------------------------------------------------------- *)
(* Prompt catalog: every registered prompt with the text it resolves to       *)
(* ------------------------------------------------------------------------- *)

type prompt_catalog = {
  pc_prompts : Prompt_registry.listed_prompt list;
  pc_held_back : (Prompt_override_persistence.entry * string) list;
}

let prompt_operator_surface_name = function
  | Prompt_registry_types.Primary -> "PRIMARY"
  | Prompt_registry_types.Fragment -> "FRAGMENT"

let prompt_operator_surface_typ =
  Schema.enum "PromptOperatorSurface"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (prompt_operator_surface_name v) ~value:v)
         [ Prompt_registry_types.Primary; Prompt_registry_types.Fragment ])

let prompt_source_name = function
  | Prompt_registry_types.Override -> "OVERRIDE"
  | Prompt_registry_types.File -> "FILE"
  | Prompt_registry_types.Missing -> "MISSING"

let prompt_source_typ =
  Schema.enum "PromptSource"
    ~doc:
      "Where a prompt's effective text came from: its override, else its \
       file, else neither."
    ~values:
      (List.map
         (fun v -> Schema.enum_value (prompt_source_name v) ~value:v)
         [ Prompt_registry_types.Override
         ; Prompt_registry_types.File
         ; Prompt_registry_types.Missing
         ])

let prompt_authoring_issue_code_typ =
  Schema.enum "PromptAuthoringIssueCode"
    ~values:[ Schema.enum_value "INVALID_OPERATOR_SURFACE" ~value:() ]

let prompt_authoring_issue_typ =
  Schema.obj "PromptAuthoringIssue"
    ~fields:
      [ Schema.field "code"
          ~typ:(Schema.non_null prompt_authoring_issue_code_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (issue : Prompt_registry_types.authoring_issue) ->
            match issue with
            | Prompt_registry_types.Invalid_operator_surface _ -> ())
      ; Schema.field "field"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (issue : Prompt_registry_types.authoring_issue) ->
            match issue with
            | Prompt_registry_types.Invalid_operator_surface _ ->
                "operator_surface")
      ; Schema.field "value"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (issue : Prompt_registry_types.authoring_issue) ->
            match issue with
            | Prompt_registry_types.Invalid_operator_surface { value; _ } ->
                value)
      ; Schema.field "sourceFile"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (issue : Prompt_registry_types.authoring_issue) ->
            match issue with
            | Prompt_registry_types.Invalid_operator_surface { source_file; _ }
              ->
                source_file)
      ]

let prompt_item_typ =
  Schema.obj "PromptItem"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.key)
      ; Schema.field "overrideDefaultMoved"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~doc:
            "True only with an override in force whose default has changed \
             since it was written. The override still applies."
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.override_default_moved)
      ; Schema.field "category"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.category)
      ; Schema.field "operatorSurface"
          ~typ:(Schema.non_null prompt_operator_surface_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.operator_surface)
      ; Schema.field "authoringIssues"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null prompt_authoring_issue_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.authoring_issues)
      ; Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.description)
      ; Schema.field "effective"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.effective)
      ; Schema.field "fileValue" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.file_value)
      ; Schema.field "overrideValue" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.override_value)
      ; Schema.field "filePath" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.file_path)
      ; Schema.field "fileExists"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.file_exists)
      ; Schema.field "source"
          ~typ:(Schema.non_null prompt_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.source)
      ; Schema.field "hasOverride"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.has_override)
      ; Schema.field "charCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            String.length
              p.Prompt_registry.resolution.Prompt_registry.effective)
      ; Schema.field "requiredFile"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.required_file)
      ; Schema.field "templateVariables"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.template_variables)
      ]

let prompt_held_back_typ =
  Schema.obj "PromptHeldBack"
    ~doc:
      "A saved override that is on disk and not in force, with the reason."
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((entry : Prompt_override_persistence.entry), _reason) ->
              entry.Prompt_override_persistence.key)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((entry : Prompt_override_persistence.entry), _reason) ->
              String.length entry.Prompt_override_persistence.value)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_entry, reason) -> reason)
      ]

let prompt_catalog_typ =
  Schema.obj "PromptCatalog"
    ~fields:
      [ Schema.field "prompts"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null prompt_item_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : prompt_catalog) -> c.pc_prompts)
      ; Schema.field "heldBack"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null prompt_held_back_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : prompt_catalog) -> c.pc_held_back)
      ]

let dashboard_cache_stats_typ =
  Schema.obj "DashboardCacheStats"
    ~fields:
      [ Schema.field "entries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.entries)
      ; Schema.field "fresh"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.fresh)
      ; Schema.field "stale"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.stale)
      ; Schema.field "expired"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.expired)
      ; Schema.field "computing"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.computing)
      ; Schema.field "maxEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.max_entries)
      ; Schema.field "hitsTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.hits_total)
      ; Schema.field "missesTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.misses_total)
      ; Schema.field "hitRatio"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.hit_ratio)
      ; Schema.field "timeoutCircuitOpen"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.timeout_circuit_open)
      ; Schema.field "timeoutCircuitTracked"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.timeout_circuit_tracked)
      ; Schema.field "entriesTruncatedTo"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) -> s.entries_truncated_to)
      ; Schema.field "entryDetails"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null dashboard_cache_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : cache_stats_snapshot) ->
            List.map wrap_cache_entry s.entry_details)
      ; keyset_connection_field
          ~doc:
            "Relay cursor connection over the snapshot's truncated cache entry \
             window (up to entriesTruncatedTo), sorted canonically by \
             ascending cache key with keyset cursors; totalCount reflects the \
             truncated window, not DashboardCacheStats.entries."
          ~name:"entriesConnection" ~codec:dashboard_cache_entry_key_codec
          ~key_of:cache_entry_key ~map_node:wrap_cache_entry
          ~conn_typ:dashboard_cache_entry_connection_typ
          ~items:(fun (s : cache_stats_snapshot) ->
            List.sort
              (fun left right ->
                String.compare (cache_entry_key left) (cache_entry_key right))
              s.entry_details)
      ]

(* ------------------------------------------------------------------------- *)
(* Runtime defaults                                                          *)
(* ------------------------------------------------------------------------- *)

type runtime_default_entry = {
  rde_id : string;
  rde_provider : string;
  rde_model : string;
  rde_max_context : int;
  rde_is_default : bool;
  rde_supports_image_input : bool;
  rde_supports_image_output : bool;
}

type runtime_defaults_snapshot = {
  rd_generated_at : string;
  rd_config_path : string option;
  rd_default_runtime_id : string option;
  rd_default_model : string option;
  rd_default_max_context : int option;
  rd_runtimes : runtime_default_entry list;
  rd_media : Runtime_schema.media_overrides;
}

(* Reads the immutable loaded-state snapshot directly; raising accessors such
   as [Runtime.get_default_runtime_id] are avoided so uninitialized state
   surfaces as [None] / [[]]. *)
let load_runtime_defaults_snapshot () : runtime_defaults_snapshot =
  let snapshot = Runtime.dashboard_runtime_defaults_snapshot () in
  let default = snapshot.Runtime.default_runtime in
  let entry (rt : Runtime_instance.t) : runtime_default_entry =
    let media_caps = Runtime_instance.effective_media_capabilities rt in
    {
      rde_id = rt.id;
      rde_provider = rt.provider.Runtime_schema.display_name;
      rde_model = rt.model.Runtime_schema.api_name;
      rde_max_context = Runtime_instance.max_context_of_runtime rt;
      rde_is_default = rt.binding.Runtime_schema.is_default;
      rde_supports_image_input =
        Llm_provider.Capabilities.supports_image_input_of_media media_caps;
      rde_supports_image_output =
        Llm_provider.Capabilities.supports_image_output_of_media media_caps;
    }
  in
  {
    rd_generated_at = Masc_domain.now_iso ();
    rd_config_path = snapshot.Runtime.config_path;
    rd_default_runtime_id =
      Option.map (fun (rt : Runtime_instance.t) -> rt.id) default;
    rd_default_model =
      Option.map
        (fun (rt : Runtime_instance.t) -> rt.model.Runtime_schema.api_name)
        default;
    rd_default_max_context =
      Option.map Runtime_instance.max_context_of_runtime default;
    rd_runtimes = List.map entry snapshot.Runtime.runtimes;
    rd_media = snapshot.Runtime.media;
  }

let runtime_media_overrides_typ =
  Schema.obj "RuntimeMediaOverrides"
    ~fields:
      [ Schema.field "visionReader"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_schema.media_overrides) ->
            m.vision_reader)
      ; Schema.field "imageGenerator"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_schema.media_overrides) ->
            m.image_generator)
      ]

let runtime_default_entry_typ =
  Schema.obj "RuntimeDefaultEntry"
    ~fields:
      (* Not [id]: Relay keys a store record by any [id] it reads, and a
         runtime name is not a global [Node] id. *)
      [ Schema.field "runtimeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : runtime_default_entry) -> e.rde_id)
      ; Schema.field "provider"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : runtime_default_entry) -> e.rde_provider)
      ; Schema.field "model"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : runtime_default_entry) -> e.rde_model)
      ; Schema.field "maxContext"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : runtime_default_entry) -> e.rde_max_context)
      ; Schema.field "isDefault"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (e : runtime_default_entry) -> e.rde_is_default)
      ; Schema.field "supportsImageInput"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (e : runtime_default_entry) ->
            e.rde_supports_image_input)
      ; Schema.field "supportsImageOutput"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (e : runtime_default_entry) ->
            e.rde_supports_image_output)
      ]

let preset_manifest_typ =
  Schema.obj "PresetManifest"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.preset_name)
      ; Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.preset_description)
      ; Schema.field "createdAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.preset_created_at)
      ; Schema.field "overrideCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.override_count)
      ; Schema.field "overrideKeys"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.override_keys)
      ; Schema.field "keepers"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.keepers)
      ; Schema.field "assignmentCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.assignment_count)
      ; Schema.field "laneCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.lane_count)
      ]

(* A preset directory that could not be read, as {!Prompt_preset.listing}
   pairs it: the directory name and the reason. *)
let preset_unreadable_typ =
  Schema.obj "PresetUnreadable"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((name, _reason) : string * string) -> name)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_name, reason) : string * string) -> reason)
      ]

let presets_listing_typ =
  Schema.obj "PresetsListing"
    ~fields:
      [ Schema.field "presets"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null preset_manifest_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.listing) -> l.presets)
      ; Schema.field "unreadable"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_unreadable_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.listing) -> l.unreadable)
      ]

type preset_saved_setting_state =
  | Pss_unrecorded
  | Pss_cleared
  | Pss_value
[@@deriving enumerate]

let preset_saved_setting_state_name = function
  | Pss_unrecorded -> "UNRECORDED"
  | Pss_cleared -> "CLEARED"
  | Pss_value -> "VALUE"

let preset_saved_setting_state_typ =
  Schema.enum "PresetSavedSettingState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (preset_saved_setting_state_name v) ~value:v)
         all_of_preset_saved_setting_state)

let preset_int_setting_typ =
  Schema.obj "PresetIntSetting"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null preset_saved_setting_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : int Prompt_preset.saved_setting) ->
            match s with
            | Prompt_preset.Unrecorded -> Pss_unrecorded
            | Prompt_preset.Recorded None -> Pss_cleared
            | Prompt_preset.Recorded (Some _) -> Pss_value)
      ; Schema.field "value"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (s : int Prompt_preset.saved_setting) ->
            match s with
            | Prompt_preset.Recorded (Some v) -> Some v
            | Prompt_preset.Unrecorded | Prompt_preset.Recorded None -> None)
      ]

let preset_bool_setting_typ =
  Schema.obj "PresetBoolSetting"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null preset_saved_setting_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : bool Prompt_preset.saved_setting) ->
            match s with
            | Prompt_preset.Unrecorded -> Pss_unrecorded
            | Prompt_preset.Recorded None -> Pss_cleared
            | Prompt_preset.Recorded (Some _) -> Pss_value)
      ; Schema.field "value"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (s : bool Prompt_preset.saved_setting) ->
            match s with
            | Prompt_preset.Recorded (Some v) -> Some v
            | Prompt_preset.Unrecorded | Prompt_preset.Recorded None -> None)
      ]

let preset_preserved_lane_setting_typ =
  Schema.obj "PresetPreservedLaneSetting"
    ~fields:
      [ Schema.field "lane"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((lane, _setting) : string * string) -> lane)
      ; Schema.field "setting"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_lane, setting) : string * string) -> setting)
      ]

let preset_skipped_lane_typ =
  Schema.obj "PresetSkippedLane"
    ~fields:
      [ Schema.field "lane"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((lane, _reason) : string * string) -> lane)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_lane, reason) : string * string) -> reason)
      ]

let preset_prompt_override_typ =
  Schema.obj "PresetPromptOverride"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) -> e.key)
      ; Schema.field "value"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) -> e.value)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) ->
            String.length e.value)
      ; Schema.field "authoredAgainst"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) ->
            e.authored_against)
      ; Schema.field "templateVariables"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) ->
            e.template_variables)
      ]

let preset_instruction_typ =
  Schema.obj "PresetInstruction"
    ~fields:
      [ Schema.field "keeperFile"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((file, _text) : string * string) -> file)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_file, text) : string * string) ->
            String.length text)
      ; Schema.field "text"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_file, text) : string * string) -> text)
      ]

let preset_assignment_typ =
  Schema.obj "PresetAssignment"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((keeper, _runtime) : string * string) -> keeper)
      ; Schema.field "runtime"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_keeper, runtime) : string * string) -> runtime)
      ]

let preset_lane_typ =
  Schema.obj "PresetLane"
    ~fields:
      [ Schema.field "laneId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.lane) ->
            Prompt_preset.lane_key l.owner)
      ; Schema.field "available"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.lane) ->
            match l.owner with
            | Prompt_preset.Current_lane _ -> true
            | Prompt_preset.Unavailable_lane _ -> false)
      ; Schema.field "enabled"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.lane) -> l.enabled)
      ; Schema.field "slots"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.lane) -> l.slots)
      ; Schema.field "cliSlots"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.lane) -> l.cli_slots)
      ; Schema.field "maxOutputTokens"
          ~typ:(Schema.non_null preset_int_setting_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.lane) -> l.max_output_tokens)
      ; Schema.field "thinking"
          ~typ:(Schema.non_null preset_bool_setting_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.lane) -> l.thinking)
      ]

let preset_snapshot_typ =
  Schema.obj "PresetSnapshot"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.name)
      ; Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.description)
      ; Schema.field "createdAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.created_at)
      ; Schema.field "preservedLaneSettings"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_preserved_lane_setting_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) ->
            Prompt_preset.preserved_lane_settings s.lanes)
      ; Schema.field "skippedLanes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_skipped_lane_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) ->
            Prompt_preset.skipped_lanes s.lanes)
      ; Schema.field "promptOverrides"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_prompt_override_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.prompt_overrides)
      ; Schema.field "instructions"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_instruction_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.instructions)
      ; Schema.field "assignments"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_assignment_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.assignments)
      ; Schema.field "lanes"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null preset_lane_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.lanes)
      ]

type preset_saved_settings_status =
  | Psss_matches
  | Psss_differs
  | Psss_unavailable
[@@deriving enumerate]

let preset_saved_settings_status_name = function
  | Psss_matches -> "MATCHES"
  | Psss_differs -> "DIFFERS"
  | Psss_unavailable -> "UNAVAILABLE"

let preset_saved_settings_status_typ =
  Schema.enum "PresetSavedSettingsStatus"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (preset_saved_settings_status_name v) ~value:v)
         all_of_preset_saved_settings_status)

let preset_saved_settings_typ =
  Schema.obj "PresetSavedSettings"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null preset_saved_settings_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : (bool, string) result) ->
            match r with
            | Ok true -> Psss_matches
            | Ok false -> Psss_differs
            | Error _ -> Psss_unavailable)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : (bool, string) result) ->
            match r with Ok _ -> None | Error reason -> Some reason)
      ]

type preset_prompt_file_row =
  { ppf_key : string
  ; ppf_path : string option
  ; ppf_source : Prompt_registry_types.prompt_source
  }

let preset_prompt_file_typ =
  Schema.obj "PresetPromptFile"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : preset_prompt_file_row) -> r.ppf_key)
      ; Schema.field "path"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : preset_prompt_file_row) -> r.ppf_path)
      ; Schema.field "source"
          ~typ:(Schema.non_null prompt_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : preset_prompt_file_row) -> r.ppf_source)
      ]

type preset_default_prompts_status =
  | Pdps_unknown
  | Pdps_matches
  | Pdps_differs
[@@deriving enumerate]

let preset_default_prompts_status_name = function
  | Pdps_unknown -> "UNKNOWN"
  | Pdps_matches -> "MATCHES"
  | Pdps_differs -> "DIFFERS"

let preset_default_prompts_status_typ =
  Schema.enum "PresetDefaultPromptsStatus"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (preset_default_prompts_status_name v) ~value:v)
         all_of_preset_default_prompts_status)

let preset_default_prompt_change_typ =
  Schema.obj "PresetDefaultPromptChange"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((key, _, _) : string * string option * string option) ->
            key)
      ; Schema.field "savedSha256"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((_, saved, _) : string * string option * string option) ->
            saved)
      ; Schema.field "currentSha256"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _
              ((_, _, current) : string * string option * string option) ->
            current)
      ]

let preset_default_prompts_typ =
  Schema.obj "PresetDefaultPrompts"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null preset_default_prompts_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Prompt_preset.default_comparison) ->
            match c with
            | Prompt_preset.Defaults_unknown -> Pdps_unknown
            | Prompt_preset.Defaults_match -> Pdps_matches
            | Prompt_preset.Defaults_differ _ -> Pdps_differs)
      ; Schema.field "changes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_default_prompt_change_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Prompt_preset.default_comparison) ->
            match c with
            | Prompt_preset.Defaults_unknown | Prompt_preset.Defaults_match -> []
            | Prompt_preset.Defaults_differ changes -> changes)
      ]

type preset_detail_found =
  { pdf_snapshot : Prompt_preset.snapshot
  ; pdf_directory : string
  ; pdf_saved_settings : (bool, string) result
  ; pdf_prompt_files : preset_prompt_file_row list
  ; pdf_default_prompts : Prompt_preset.default_comparison
  }

let preset_detail_found_typ =
  Schema.obj "PresetDetailFound"
    ~fields:
      [ Schema.field "preset"
          ~typ:(Schema.non_null preset_snapshot_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_snapshot)
      ; Schema.field "directory"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_directory)
      ; Schema.field "savedSettings"
          ~typ:(Schema.non_null preset_saved_settings_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_saved_settings)
      ; Schema.field "promptFiles"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_prompt_file_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_prompt_files)
      ; Schema.field "defaultPrompts"
          ~typ:(Schema.non_null preset_default_prompts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_default_prompts)
      ]

let preset_detail_not_found_typ =
  Schema.obj "PresetDetailNotFound"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (name : string) -> name)
      ]

let preset_detail_unavailable_typ =
  Schema.obj "PresetDetailUnavailable"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((name, _reason) : string * string) -> name)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_name, reason) : string * string) -> reason)
      ]

let preset_detail_result_typ :
    (ctx, [ `PresetDetailResult ]) Schema.abstract_typ =
  Schema.union "PresetDetailResult"

let preset_detail_as_found =
  Schema.add_type preset_detail_result_typ preset_detail_found_typ

let preset_detail_as_not_found =
  Schema.add_type preset_detail_result_typ preset_detail_not_found_typ

let preset_detail_as_unavailable =
  Schema.add_type preset_detail_result_typ preset_detail_unavailable_typ

(* ------------------------------------------------------------------------- *)
(* Runtime metrics history                                                    *)
(*                                                                           *)
(* The last day of every Keeper's decisions and of the cost ledger, per       *)
(* runtime that answered. A decision log that cannot be read is its own      *)
(* answer, never an empty history labelled ready.                            *)
(* ------------------------------------------------------------------------- *)

let runtime_metrics_cached_input_typ =
  Schema.obj "RuntimeMetricsCachedInput"
    ~fields:
      [ Schema.field "inputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Model_inference_metrics.cached_input) ->
            c.ci_input_tokens)
      ; Schema.field "cacheReadTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Model_inference_metrics.cached_input) ->
            c.ci_cache_read_tokens)
      ; Schema.field "sampleCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Model_inference_metrics.cached_input) ->
            c.ci_sample_count)
      ]

let runtime_metrics_bucket_typ =
  Schema.obj "RuntimeMetricsBucket"
    ~fields:
      [ Schema.field "tsStart"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_ts_start)
      ; Schema.field "entryCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_entry_count)
      ; Schema.field "successCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_success_count)
      ; Schema.field "errorCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_error_count)
      ; Schema.field "p50LatencyMs"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_p50_latency_ms)
      ; Schema.field "p95LatencyMs"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_p95_latency_ms)
      ; Schema.field "errorRate"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_error_rate)
      ; Schema.field "totalCostUsd"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_total_cost_usd)
      ; Schema.field "cacheHitRatio"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_cache_hit_ratio)
      ; Schema.field "cachedInput"
          ~typ:runtime_metrics_cached_input_typ
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_cached_input)
      ; Schema.field "inputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_input_tokens)
      ; Schema.field "outputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_output_tokens)
      ; Schema.field "cacheReadTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_cache_read_tokens)
      ]

let runtime_metrics_runtime_typ =
  Schema.obj "RuntimeMetricsRuntime"
    ~fields:
      [ Schema.field "runtimeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.model_id)
      ; Schema.field "entryCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.entry_count)
      ; Schema.field "successCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.success_count)
      ; Schema.field "errorCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.error_count)
      ; Schema.field "avgTokPerSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.avg_tok_per_sec)
      ; Schema.field "p50LatencyMs"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.p50_latency_ms)
      ; Schema.field "p95LatencyMs"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.p95_latency_ms)
      ; Schema.field "totalInputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_input_tokens)
      ; Schema.field "totalOutputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_output_tokens)
      ; Schema.field "totalCacheReadTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_cache_read_tokens)
      ; Schema.field "totalCacheCreationTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_cache_creation_tokens)
      ; Schema.field "cachedInput"
          ~typ:runtime_metrics_cached_input_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.cached_input)
      ; Schema.field "totalCostUsd"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_cost_usd)
      ; Schema.field "totalToolCalls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_tool_calls)
      ; Schema.field "buckets"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_metrics_bucket_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.buckets)
      ; Schema.field "readingCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_reading_count)
      ]

type runtime_metrics_ready = {
  rmr_observed_at : float;
  rmr_history : Model_inference_metrics.runtime_history_ready;
}

let runtime_metrics_ready_typ =
  Schema.obj "RuntimeMetricsReady"
    ~fields:
      [ Schema.field "observedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) -> r.rmr_observed_at)
      ; Schema.field "windowMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : runtime_metrics_ready) ->
            Runtime_metrics_history.window_minutes)
      ; Schema.field "attributedEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) ->
            r.rmr_history.rh_attributed_entries)
      ; Schema.field "unattributedEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) ->
            r.rmr_history.rh_unattributed_entries)
      ; Schema.field "runtimes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_metrics_runtime_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) ->
            r.rmr_history.rh_runtimes)
      ; Schema.field "bucketMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : runtime_metrics_ready) ->
            Runtime_metrics_history.bucket_minutes)
      ; Schema.field "attributedReadings"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) ->
            r.rmr_history.rh_attributed_readings)
      ]

type runtime_metrics_unavailable_cause =
  | Rmuc_directory_unavailable
  | Rmuc_files_unreadable
  | Rmuc_rows_invalid
[@@deriving enumerate]

let runtime_metrics_unavailable_cause_name = function
  | Rmuc_directory_unavailable -> "DIRECTORY_UNAVAILABLE"
  | Rmuc_files_unreadable -> "FILES_UNREADABLE"
  | Rmuc_rows_invalid -> "ROWS_INVALID"

let runtime_metrics_unavailable_cause_typ =
  Schema.enum "RuntimeMetricsUnavailableCause"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (runtime_metrics_unavailable_cause_name v)
             ~value:v)
         all_of_runtime_metrics_unavailable_cause)

(* [unreadableFiles] answers only [FILES_UNREADABLE]; the two row counts
   answer only [ROWS_INVALID]. *)
let runtime_metrics_unavailable_typ =
  Schema.obj "RuntimeMetricsUnavailable"
    ~fields:
      [ Schema.field "cause"
          ~typ:(Schema.non_null runtime_metrics_unavailable_cause_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Model_inference_metrics.decision_read_error) ->
            match e with
            | Decision_directory_unavailable -> Rmuc_directory_unavailable
            | Decision_files_unreadable _ -> Rmuc_files_unreadable
            | Decision_rows_invalid _ -> Rmuc_rows_invalid)
      ; Schema.field "unreadableFiles"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (e : Model_inference_metrics.decision_read_error) ->
            match e with
            | Decision_files_unreadable count -> Some count
            | Decision_directory_unavailable | Decision_rows_invalid _ -> None)
      ; Schema.field "malformedRows"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (e : Model_inference_metrics.decision_read_error) ->
            match e with
            | Decision_rows_invalid { malformed_rows; _ } -> Some malformed_rows
            | Decision_directory_unavailable | Decision_files_unreadable _ ->
                None)
      ; Schema.field "schemaViolationRows"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (e : Model_inference_metrics.decision_read_error) ->
            match e with
            | Decision_rows_invalid { schema_violation_rows; _ } ->
                Some schema_violation_rows
            | Decision_directory_unavailable | Decision_files_unreadable _ ->
                None)
      ]

let runtime_metrics_observation_typ :
    (ctx, [ `RuntimeMetricsObservation ]) Schema.abstract_typ =
  Schema.union "RuntimeMetricsObservation"

let runtime_metrics_as_ready =
  Schema.add_type runtime_metrics_observation_typ runtime_metrics_ready_typ

let runtime_metrics_as_unavailable =
  Schema.add_type runtime_metrics_observation_typ
    runtime_metrics_unavailable_typ

(* Gate connectors: one reading of every registered connector. The field
   leaves out what the TUI never reads (audit rows, descriptor details and the
   transport counters), so each object holds only what a screen draws. *)
type gate_connector_connection =
  | Gcn_connected
  | Gcn_connected_unavailable
  | Gcn_disconnected
  | Gcn_offline
  | Gcn_stale
[@@deriving enumerate]

let gate_connector_connection_of
    : Channel_gate_connector.connection -> gate_connector_connection = function
  | Connected -> Gcn_connected
  | Connected_unavailable -> Gcn_connected_unavailable
  | Disconnected -> Gcn_disconnected
  | Offline -> Gcn_offline
  | Stale -> Gcn_stale

let gate_connector_connection_name = function
  | Gcn_connected -> "CONNECTED"
  | Gcn_connected_unavailable -> "CONNECTED_UNAVAILABLE"
  | Gcn_disconnected -> "DISCONNECTED"
  | Gcn_offline -> "OFFLINE"
  | Gcn_stale -> "STALE"

let gate_connector_connection_typ =
  Schema.enum "GateConnectorConnection"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_connection_name v) ~value:v)
         all_of_gate_connector_connection)

(* Slack has no [IDENTIFYING] or [RESUMING]. *)
type gate_connector_gateway_state =
  | Ggs_disconnected
  | Ggs_awaiting_hello
  | Ggs_identifying
  | Ggs_resuming
  | Ggs_connected
  | Ggs_reconnect_pending
  | Ggs_failed
[@@deriving enumerate]

let gate_connector_gateway_state_of
    : Channel_gate_connector.gateway_state -> gate_connector_gateway_state =
  function
  | Gateway_disconnected -> Ggs_disconnected
  | Gateway_awaiting_hello -> Ggs_awaiting_hello
  | Gateway_identifying -> Ggs_identifying
  | Gateway_resuming -> Ggs_resuming
  | Gateway_connected -> Ggs_connected
  | Gateway_reconnect_pending -> Ggs_reconnect_pending
  | Gateway_failed -> Ggs_failed

let gate_connector_gateway_state_name = function
  | Ggs_disconnected -> "DISCONNECTED"
  | Ggs_awaiting_hello -> "AWAITING_HELLO"
  | Ggs_identifying -> "IDENTIFYING"
  | Ggs_resuming -> "RESUMING"
  | Ggs_connected -> "CONNECTED"
  | Ggs_reconnect_pending -> "RECONNECT_PENDING"
  | Ggs_failed -> "FAILED"

let gate_connector_gateway_state_typ =
  Schema.enum "GateConnectorGatewayState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_gateway_state_name v) ~value:v)
         all_of_gate_connector_gateway_state)

type gate_connector_directory_phase =
  | Gdp_not_started
  | Gdp_refreshing
  | Gdp_complete
  | Gdp_partial
[@@deriving enumerate]

let gate_connector_directory_phase_of
    : Channel_gate_connector.directory_phase -> gate_connector_directory_phase =
  function
  | Directory_not_started -> Gdp_not_started
  | Directory_refreshing -> Gdp_refreshing
  | Directory_complete -> Gdp_complete
  | Directory_partial -> Gdp_partial

let gate_connector_directory_phase_name = function
  | Gdp_not_started -> "NOT_STARTED"
  | Gdp_refreshing -> "REFRESHING"
  | Gdp_complete -> "COMPLETE"
  | Gdp_partial -> "PARTIAL"

let gate_connector_directory_phase_typ =
  Schema.enum "GateConnectorDirectoryPhase"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_directory_phase_name v) ~value:v)
         all_of_gate_connector_directory_phase)

type gate_connector_target_kind =
  | Gtk_channel
  | Gtk_server
  | Gtk_direct_messages
[@@deriving enumerate]

let gate_connector_target_kind_of
    : Channel_gate_connector.target_kind -> gate_connector_target_kind =
  function
  | Channel_target -> Gtk_channel
  | Server_target -> Gtk_server
  | Direct_messages_target -> Gtk_direct_messages

let gate_connector_target_kind_name = function
  | Gtk_channel -> "CHANNEL"
  | Gtk_server -> "SERVER"
  | Gtk_direct_messages -> "DIRECT_MESSAGES"

let gate_connector_target_kind_typ =
  Schema.enum "GateConnectorTargetKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_target_kind_name v) ~value:v)
         all_of_gate_connector_target_kind)

type gate_connector_unmentioned =
  | Gum_ignore
  | Gum_passive
  | Gum_wake
[@@deriving enumerate]

let gate_connector_unmentioned_of
    : Channel_gate_connector.unmentioned -> gate_connector_unmentioned =
  function
  | Unmentioned_ignore -> Gum_ignore
  | Unmentioned_passive -> Gum_passive
  | Unmentioned_wake -> Gum_wake

let gate_connector_unmentioned_name = function
  | Gum_ignore -> "IGNORE"
  | Gum_passive -> "PASSIVE"
  | Gum_wake -> "WAKE"

let gate_connector_unmentioned_typ =
  Schema.enum "GateConnectorUnmentioned"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_unmentioned_name v) ~value:v)
         all_of_gate_connector_unmentioned)

(* A connector writes "" for a value it has not observed yet. *)
let non_blank text =
  let trimmed = String.trim text in
  if String.equal trimmed "" then None else Some trimmed

let gate_connector_directory_typ =
  Schema.obj "GateConnectorDirectory"
    ~fields:
      [ Schema.field "phase"
          ~typ:(Schema.non_null gate_connector_directory_phase_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            gate_connector_directory_phase_of d.phase)
      ; Schema.field "botUserName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            d.bot_user_name)
      ; Schema.field "guildCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            d.guild_count)
      ; Schema.field "authenticationFailed"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            d.authentication_failed)
      ; Schema.field "permissionDenied"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            d.permission_denied)
      ; Schema.field "errors"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) -> d.errors)
      ]

type gate_connector_slack_app_kind =
  | Gsak_shared
  | Gsak_keeper
[@@deriving enumerate]

let gate_connector_slack_app_kind_of :
    Channel_gate_connector.slack_app_status_kind -> gate_connector_slack_app_kind = function
  | Slack_app_shared -> Gsak_shared
  | Slack_app_keeper -> Gsak_keeper

let gate_connector_slack_app_kind_name = function
  | Gsak_shared -> "SHARED"
  | Gsak_keeper -> "KEEPER"

let gate_connector_slack_app_kind_typ =
  Schema.enum "GateConnectorSlackAppKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_slack_app_kind_name v) ~value:v)
         all_of_gate_connector_slack_app_kind)

type gate_connector_slack_app_phase =
  | Gsap_not_configured
  | Gsap_verifying
  | Gsap_open
  | Gsap_closed
  | Gsap_rows_remain
  | Gsap_refused
[@@deriving enumerate]

let gate_connector_slack_app_phase_of :
    Channel_gate_connector.slack_app_phase -> gate_connector_slack_app_phase = function
  | Slack_app_not_configured -> Gsap_not_configured
  | Slack_app_verifying -> Gsap_verifying
  | Slack_app_open -> Gsap_open
  | Slack_app_closed -> Gsap_closed
  | Slack_app_rows_remain -> Gsap_rows_remain
  | Slack_app_refused -> Gsap_refused

let gate_connector_slack_app_phase_name = function
  | Gsap_not_configured -> "NOT_CONFIGURED"
  | Gsap_verifying -> "VERIFYING"
  | Gsap_open -> "OPEN"
  | Gsap_closed -> "CLOSED"
  | Gsap_rows_remain -> "ROWS_REMAIN"
  | Gsap_refused -> "REFUSED"

let gate_connector_slack_app_phase_typ =
  Schema.enum "GateConnectorSlackAppPhase"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_slack_app_phase_name v) ~value:v)
         all_of_gate_connector_slack_app_phase)

let gate_connector_slack_app_typ =
  Schema.obj "GateConnectorSlackApp"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null gate_connector_slack_app_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            gate_connector_slack_app_kind_of row.app_kind)
      ; Schema.field "keeperName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            row.keeper_name)
      ; Schema.field "phase"
          ~typ:(Schema.non_null gate_connector_slack_app_phase_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            gate_connector_slack_app_phase_of row.phase)
      ; Schema.field "connected"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            row.connected)
      ; Schema.field "gatewayState"
          ~typ:(Schema.non_null gate_connector_gateway_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            gate_connector_gateway_state_of row.gateway_state)
      ; Schema.field "botUserId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.bot_user_id non_blank)
      ; Schema.field "botName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.bot_name non_blank)
      ; Schema.field "workspaceId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.workspace_id non_blank)
      ; Schema.field "workspaceName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.workspace_name non_blank)
      ; Schema.field "error"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.error non_blank)
      ; Schema.field "remainingChannels"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            row.remaining_channels)
      ; Schema.field "remainingDirectMessages"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            row.remaining_direct_messages)
      ; Schema.field "grantedScopes"
          ~typ:(Schema.list (Schema.non_null Schema.string))
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            row.granted_scopes)
      ]

let gate_connector_slack_apps_typ =
  Schema.obj "GateConnectorSlackApps"
    ~fields:
      [ Schema.field "apps"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null gate_connector_slack_app_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.slack_apps_status) ->
            s.apps)
      ; Schema.field "strayFiles"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.slack_apps_status) ->
            s.stray_files)
      ; Schema.field "folderError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.slack_apps_status) ->
            Option.bind s.folder_error non_blank)
      ]

type gate_connector_config_phase =
  | Gcp_enabled
  | Gcp_disabled
  | Gcp_invalid
[@@deriving enumerate]

let gate_connector_config_phase_name = function
  | Gcp_enabled -> "ENABLED"
  | Gcp_disabled -> "DISABLED"
  | Gcp_invalid -> "INVALID"

let gate_connector_config_phase_typ =
  Schema.enum "GateConnectorConfigPhase"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_config_phase_name v) ~value:v)
         all_of_gate_connector_config_phase)

let gate_connector_config_state_typ =
  Schema.obj "GateConnectorConfigState"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null gate_connector_config_phase_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.config_state) ->
            match s with
            | Config_enabled -> Gcp_enabled
            | Config_disabled -> Gcp_disabled
            | Config_invalid _ -> Gcp_invalid)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.config_state) ->
            match s with
            | Config_enabled | Config_disabled -> None
            | Config_invalid reason ->
              Some
                (match non_blank reason with
                 | Some trimmed -> trimmed
                 | None -> "invalid connector configuration"))
      ]

(* [appTokenPresent] answers only for a connector that has an app token.
   [configState] keeps [DISABLED] apart from [INVALID] (with reason) so
   clients do not infer configuration faults from [enabled] or token flags.
   [lastReadyAt] is null until the transport has been ready once.
   [directory] answers only for a connector that lists its servers.
   [slackApps] answers only for Slack's per-app status table. *)
let gate_connector_gateway_typ =
  Schema.obj "GateConnectorGateway"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null gate_connector_gateway_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            gate_connector_gateway_state_of g.state)
      ; Schema.field "botTokenPresent"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            g.bot_token_present)
      ; Schema.field "appTokenPresent"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            g.app_token_present)
      ; Schema.field "configState"
          ~typ:(Schema.non_null gate_connector_config_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            g.config_state)
      ; Schema.field "triggerPolicy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            g.trigger_policy)
      ; Schema.field "lastReadyAt"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            Option.bind g.last_ready_at non_blank)
      ; Schema.field "directory"
          ~typ:gate_connector_directory_typ
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) -> g.directory)
      ; Schema.field "slackApps"
          ~typ:gate_connector_slack_apps_typ
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) -> g.slack_apps)
      ; Schema.field "enabled"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) -> g.enabled)
      ]

(* [trigger] is null when the row inherits the connector's trigger policy. *)
let gate_connector_stance_typ =
  Schema.obj "GateConnectorStance"
    ~fields:
      [ Schema.field "trigger"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.stance) -> s.trigger)
      ; Schema.field "unmentioned"
          ~typ:(Schema.non_null gate_connector_unmentioned_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.stance) ->
            gate_connector_unmentioned_of s.unmentioned)
      ]

(* [stance] is null for the channel-only rows every connector shares. *)
let gate_connector_target_typ =
  Schema.obj "GateConnectorTarget"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null gate_connector_target_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Channel_gate_connector.bound_target) ->
            gate_connector_target_kind_of t.kind)
      ; Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Channel_gate_connector.bound_target) -> t.id)
      ; Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Channel_gate_connector.bound_target) ->
            t.keeper_name)
      ; Schema.field "stance"
          ~typ:gate_connector_stance_typ
          ~args:Arg.[]
          ~resolve:(fun _ (t : Channel_gate_connector.bound_target) ->
            t.stance)
      ]

let gate_connector_bindings_read_typ =
  Schema.obj "GateConnectorBindingsRead"
    ~fields:
      [ Schema.field "targets"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null gate_connector_target_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (targets : Channel_gate_connector.bound_target list) ->
            targets)
      ]

let gate_connector_bindings_unreadable_typ =
  Schema.obj "GateConnectorBindingsUnreadable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let gate_connector_bindings_typ :
    (ctx, [ `GateConnectorBindings ]) Schema.abstract_typ =
  Schema.union "GateConnectorBindings"

let gate_connector_bindings_as_read =
  Schema.add_type gate_connector_bindings_typ gate_connector_bindings_read_typ

let gate_connector_bindings_as_unreadable =
  Schema.add_type gate_connector_bindings_typ
    gate_connector_bindings_unreadable_typ

type gate_connector_binding_shape =
  | Gcbs_channel_only
  | Gcbs_stanced_targets
  | Gcbs_channel_and_direct_messages
[@@deriving enumerate]

let gate_connector_binding_shape_name = function
  | Gcbs_channel_only -> "CHANNEL_ONLY"
  | Gcbs_stanced_targets -> "STANCED_TARGETS"
  | Gcbs_channel_and_direct_messages -> "CHANNEL_AND_DIRECT_MESSAGES"

let gate_connector_binding_shape_of :
    Channel_gate_connector.target_rows -> gate_connector_binding_shape =
  function
  | Channel_rows -> Gcbs_channel_only
  | Stanced_rows _ -> Gcbs_stanced_targets
  | Channel_and_direct_messages_rows _ -> Gcbs_channel_and_direct_messages

let gate_connector_binding_shape_typ =
  Schema.enum "GateConnectorBindingShape"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_binding_shape_name v) ~value:v)
         all_of_gate_connector_binding_shape)

type gate_connector_credential_source =
  | Gccs_file
  | Gccs_env
  | Gccs_none
[@@deriving enumerate]

let gate_connector_credential_source_name = function
  | Gccs_file -> "FILE"
  | Gccs_env -> "ENV"
  | Gccs_none -> "NONE"

let gate_connector_credential_source_of :
    Channel_gate_connector.credential_source -> gate_connector_credential_source =
  function
  | Credential_file -> Gccs_file
  | Credential_env -> Gccs_env
  | Credential_none -> Gccs_none

let gate_connector_credential_source_typ =
  Schema.enum "GateConnectorCredentialSource"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_credential_source_name v) ~value:v)
         all_of_gate_connector_credential_source)

let gate_connector_direct_messages_row_typ =
  Schema.obj "GateConnectorDirectMessagesRow"
    ~fields:
      [ Schema.field "teamId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.direct_messages_row) ->
            row.dm_team_id)
      ; Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.direct_messages_row) ->
            row.dm_keeper_name)
      ]

let gate_connector_direct_messages_read_typ =
  Schema.obj "GateConnectorDirectMessagesRead"
    ~fields:
      [ Schema.field "rows"
          ~typ:
            (Schema.non_null
               (Schema.list
                  (Schema.non_null gate_connector_direct_messages_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _
              (rows : Channel_gate_connector.direct_messages_row list) -> rows)
      ]

let gate_connector_direct_messages_unreadable_typ =
  Schema.obj "GateConnectorDirectMessagesUnreadable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let gate_connector_direct_messages_rows_typ :
    (ctx, [ `GateConnectorDirectMessagesRows ]) Schema.abstract_typ =
  Schema.union "GateConnectorDirectMessagesRows"

let gate_connector_direct_messages_as_read =
  Schema.add_type gate_connector_direct_messages_rows_typ
    gate_connector_direct_messages_read_typ

let gate_connector_direct_messages_as_unreadable =
  Schema.add_type gate_connector_direct_messages_rows_typ
    gate_connector_direct_messages_unreadable_typ

type gate_connector_direct_messages_view =
  { gcdm_workspace_id : string option
  ; gcdm_rows : (Channel_gate_connector.direct_messages_row list, string) result
  }

let gate_connector_direct_messages_typ =
  Schema.obj "GateConnectorDirectMessages"
    ~fields:
      [ Schema.field "workspaceId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : gate_connector_direct_messages_view) ->
            Option.bind v.gcdm_workspace_id non_blank)
      ; Schema.field "rows"
          ~typ:(Schema.non_null gate_connector_direct_messages_rows_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : gate_connector_direct_messages_view) ->
            match v.gcdm_rows with
            | Ok rows -> gate_connector_direct_messages_as_read rows
            | Error reason -> gate_connector_direct_messages_as_unreadable reason)
      ]

let gate_connector_imessage_config_typ =
  Schema.obj "GateConnectorImessageConfig"
    ~fields:
      [ Schema.field "replyMode"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.reply_mode)
      ; Schema.field "pollIntervalSec"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.poll_interval_sec)
      ; Schema.field "chatDbPath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.chat_db_path)
      ; Schema.field "selfChatGuid"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.self_chat_guid)
      ; Schema.field "selfChatGuidConfigured"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.self_chat_guid_configured)
      ; Schema.field "cursorPath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.cursor_path)
      ]

type gate_connector_imessage_poll_state =
  | Gcips_not_started
  | Gcips_polling
  | Gcips_degraded
[@@deriving enumerate]

let gate_connector_imessage_poll_state_name = function
  | Gcips_not_started -> "NOT_STARTED"
  | Gcips_polling -> "POLLING"
  | Gcips_degraded -> "DEGRADED"

let gate_connector_imessage_poll_state_of :
    Channel_gate_connector.imessage_poll_state ->
    gate_connector_imessage_poll_state = function
  | Imessage_not_started -> Gcips_not_started
  | Imessage_polling -> Gcips_polling
  | Imessage_degraded -> Gcips_degraded

let gate_connector_imessage_poll_state_typ =
  Schema.enum "GateConnectorImessagePollState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (gate_connector_imessage_poll_state_name v)
             ~value:v)
         all_of_gate_connector_imessage_poll_state)

type gate_connector_imessage_reply_mode =
  | Gcirm_self_chat
  | Gcirm_source_chat
[@@deriving enumerate]

let gate_connector_imessage_reply_mode_name = function
  | Gcirm_self_chat -> "SELF_CHAT"
  | Gcirm_source_chat -> "SOURCE_CHAT"

let gate_connector_imessage_reply_mode_of :
    Channel_gate_connector.imessage_reply_mode ->
    gate_connector_imessage_reply_mode = function
  | Imessage_self_chat -> Gcirm_self_chat
  | Imessage_source_chat -> Gcirm_source_chat

let gate_connector_imessage_reply_mode_typ =
  Schema.enum "GateConnectorImessageReplyMode"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (gate_connector_imessage_reply_mode_name v)
             ~value:v)
         all_of_gate_connector_imessage_reply_mode)

let gate_connector_imessage_status_typ =
  Schema.obj "GateConnectorImessageStatus"
    ~fields:
      [ Schema.field "pollState"
          ~typ:(Schema.non_null gate_connector_imessage_poll_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            gate_connector_imessage_poll_state_of im.poll_state)
      ; Schema.field "replyMode"
          ~typ:(Schema.non_null gate_connector_imessage_reply_mode_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            gate_connector_imessage_reply_mode_of im.reply_mode)
      ; Schema.field "selfChatGuid"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            im.self_chat_guid)
      ; Schema.field "cursorRowid"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            im.cursor_rowid)
      ; Schema.field "chatDbReadable"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            im.chat_db_readable)
      ]

type gate_connector_row = {
  gcr_connector_id : string;
  gcr_display_name : string;
  gcr_channel : string;
  gcr_snapshot : Channel_gate_connector.snapshot;
}

let gate_connector_typ =
  Schema.obj "GateConnector"
    ~fields:
      [ Schema.field "connectorId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) -> r.gcr_connector_id)
      ; Schema.field "displayName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) -> r.gcr_display_name)
      ; Schema.field "connection"
          ~typ:(Schema.non_null gate_connector_connection_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            gate_connector_connection_of
              (Channel_gate_connector.connection
                 ~available:r.gcr_snapshot.available
                 ~connected:r.gcr_snapshot.connected
                 ~stale:r.gcr_snapshot.stale))
      ; Schema.field "error"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            non_blank r.gcr_snapshot.error)
      ; Schema.field "bindings"
          ~typ:(Schema.non_null gate_connector_bindings_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            match Channel_gate_connector.bindings r.gcr_snapshot with
            | Bindings_read targets -> gate_connector_bindings_as_read targets
            | Bindings_unreadable reason ->
                gate_connector_bindings_as_unreadable reason)
      ; Schema.field "gateway"
          ~typ:gate_connector_gateway_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) -> Channel_gate_connector.gateway r.gcr_snapshot)
      ; Schema.field "channel"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) -> r.gcr_channel)
      ; Schema.field "connected"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) -> r.gcr_snapshot.connected)
      ; Schema.field "enabled"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            Channel_gate_connector.enabled r.gcr_snapshot)
      ; Schema.field "configState"
          ~typ:(Schema.non_null gate_connector_config_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            Channel_gate_connector.config_state r.gcr_snapshot)
      ; Schema.field "botTokenPresent"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            r.gcr_snapshot.bot_token_present)
      ; Schema.field "credentialSource"
          ~typ:gate_connector_credential_source_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            Option.map gate_connector_credential_source_of
              r.gcr_snapshot.credential_source)
      ; Schema.field "bindingShape"
          ~typ:(Schema.non_null gate_connector_binding_shape_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            gate_connector_binding_shape_of r.gcr_snapshot.target_rows)
      ; Schema.field "directMessages"
          ~typ:gate_connector_direct_messages_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            match r.gcr_snapshot.target_rows with
            | Channel_and_direct_messages_rows gcdm_rows ->
                Some
                  { gcdm_workspace_id = r.gcr_snapshot.workspace_id
                  ; gcdm_rows
                  }
            | Channel_rows | Stanced_rows _ -> None)
      ; Schema.field "imessageConfig"
          ~typ:gate_connector_imessage_config_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) ->
            r.gcr_snapshot.imessage_config)
      ; Schema.field "imessage"
          ~typ:gate_connector_imessage_status_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_row) -> r.gcr_snapshot.imessage)
      ]

(* The field does not return the audit rows. One is the smallest read the
   REST route allows. *)
let gate_connector_audit_limit = 1

(* The names a connector has seen for its channels, servers and people. The
   route also takes [role]; it answers no such scope, so the schema has none. *)
type gate_connector_name_scope =
  | Gns_channel
  | Gns_server
  | Gns_person
[@@deriving enumerate]

let gate_connector_name_scope_name = function
  | Gns_channel -> "CHANNEL"
  | Gns_server -> "SERVER"
  | Gns_person -> "PERSON"

let keeper_scope_of_gate_connector_name_scope = function
  | Gns_channel -> Keeper_connector_names.Channel
  | Gns_server -> Keeper_connector_names.Server
  | Gns_person -> Keeper_connector_names.Person

let gate_connector_name_scope_typ =
  Schema.enum "GateConnectorNameScope"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_name_scope_name v) ~value:v)
         all_of_gate_connector_name_scope)

let gate_connector_name_scope_arg_typ =
  Arg.enum "GateConnectorNameScope"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_name_scope_name v) ~value:v)
         all_of_gate_connector_name_scope)

type gate_connector_names_row =
  { gcn_connector_id : string
  ; gcn_scope : gate_connector_name_scope
  ; gcn_after_id : string option
  ; gcn_page : Keeper_connector_names.page
  }

let gate_connector_name_mapping_typ =
  Schema.obj "GateConnectorNameMapping"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((id, _name) : string * string) -> id)
      ; Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_id, name) : string * string) -> name)
      ]

let gate_connector_names_typ =
  Schema.obj "GateConnectorNames"
    ~fields:
      [ Schema.field "connectorId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) -> r.gcn_connector_id)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) -> r.gcn_page.total)
      ; Schema.field "hasMore"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) ->
            r.gcn_page.has_more)
      ; Schema.field "mappings"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null gate_connector_name_mapping_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) ->
            r.gcn_page.mappings)
      ; Schema.field "scope"
          ~typ:(Schema.non_null gate_connector_name_scope_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) -> r.gcn_scope)
      ; Schema.field "afterId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) -> r.gcn_after_id)
      ; Schema.field "nextAfterId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) ->
            r.gcn_page.next_after_id)
      ]

(* One Keeper's Board-attention counts, read from its candidate and partition
   ledgers. A section that is [null] is absent, and a ledger that could not be
   read is a read error, never an empty section. *)
let keeper_board_attention_held_reason_name :
    Keeper_board_attention_status.held_reason -> string = function
  | Keeper_board_attention_status.Candidate_membership_conflict ->
      "CANDIDATE_MEMBERSHIP_CONFLICT"
  | Keeper_board_attention_status.Durable_partition_invariant ->
      "DURABLE_PARTITION_INVARIANT"
  | Keeper_board_attention_status.Exact_flow_replayed -> "EXACT_FLOW_REPLAYED"
  | Keeper_board_attention_status.Exact_flow_bookkeeping_failed ->
      "EXACT_FLOW_BOOKKEEPING_FAILED"
  | Keeper_board_attention_status.Exact_completion_failed ->
      "EXACT_COMPLETION_FAILED"
  | Keeper_board_attention_status.Unexpected_worker_failure ->
      "UNEXPECTED_WORKER_FAILURE"
  | Keeper_board_attention_status.Exact_execution_quarantined ->
      "EXACT_EXECUTION_QUARANTINED"

let keeper_board_attention_held_reason_typ =
  Schema.enum "KeeperBoardAttentionHeldReason"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (keeper_board_attention_held_reason_name v)
             ~value:v)
         Keeper_board_attention_status.all_of_held_reason)

let keeper_board_attention_waiting_typ =
  Schema.obj "KeeperBoardAttentionWaiting"
    ~fields:
      [ Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_board_attention_status.waiting) ->
            w.count)
      ; Schema.field "oldestCreatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_board_attention_status.waiting) ->
            w.oldest_created_at)
      ]

let keeper_board_attention_failed_typ =
  Schema.obj "KeeperBoardAttentionFailed"
    ~fields:
      [ Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_board_attention_status.failed) ->
            f.count)
      ; Schema.field "latestFailedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_board_attention_status.failed) ->
            f.latest_failed_at)
      ]

let keeper_board_attention_held_typ =
  Schema.obj "KeeperBoardAttentionHeld"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null keeper_board_attention_held_reason_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (h : Keeper_board_attention_status.held) ->
            h.reason)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (h : Keeper_board_attention_status.held) -> h.count)
      ; Schema.field "latestBlockedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (h : Keeper_board_attention_status.held) ->
            h.latest_blocked_at)
      ]

let keeper_board_attention_keeper_typ =
  Schema.obj "KeeperBoardAttentionKeeper"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_board_attention_status.keeper_status) ->
            k.keeper_name)
      ; Schema.field "waiting"
          ~typ:keeper_board_attention_waiting_typ
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_board_attention_status.keeper_status) ->
            k.waiting)
      ; Schema.field "failed"
          ~typ:keeper_board_attention_failed_typ
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_board_attention_status.keeper_status) ->
            k.failed)
      ; Schema.field "held"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_board_attention_held_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_board_attention_status.keeper_status) ->
            k.held)
      ]

let keeper_board_attention_ledger_typ =
  Schema.enum "KeeperBoardAttentionLedger"
    ~values:
      [ Schema.enum_value "CANDIDATE"
          ~value:Keeper_board_attention_status.Candidate_ledger
      ; Schema.enum_value "PARTITION"
          ~value:Keeper_board_attention_status.Partition_ledger
      ]

let keeper_board_attention_ledger_unavailable_typ =
  Schema.obj "KeeperBoardAttentionLedgerUnavailable"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_board_attention_status.read_error) ->
            e.keeper_name)
      ; Schema.field "ledger"
          ~typ:(Schema.non_null keeper_board_attention_ledger_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_board_attention_status.read_error) ->
            e.ledger)
      ]

let keeper_board_attention_rows_unreadable_typ =
  Schema.obj "KeeperBoardAttentionRowsUnreadable"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((e, _rows) : Keeper_board_attention_status.read_error * int) ->
            e.keeper_name)
      ; Schema.field "ledger"
          ~typ:(Schema.non_null keeper_board_attention_ledger_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((e, _rows) : Keeper_board_attention_status.read_error * int) ->
            e.ledger)
      ; Schema.field "rows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((_e, rows) : Keeper_board_attention_status.read_error * int) ->
            rows)
      ]

let keeper_board_attention_read_error_typ :
    (ctx, [ `KeeperBoardAttentionReadError ]) Schema.abstract_typ =
  Schema.union "KeeperBoardAttentionReadError"

let keeper_board_attention_error_as_unavailable =
  Schema.add_type keeper_board_attention_read_error_typ
    keeper_board_attention_ledger_unavailable_typ

let keeper_board_attention_error_as_rows_unreadable =
  Schema.add_type keeper_board_attention_read_error_typ
    keeper_board_attention_rows_unreadable_typ

let wrap_keeper_board_attention_error
    (e : Keeper_board_attention_status.read_error) =
  match e.problem with
  | Keeper_board_attention_status.Ledger_unavailable ->
      keeper_board_attention_error_as_unavailable e
  | Keeper_board_attention_status.Rows_unreadable rows ->
      keeper_board_attention_error_as_rows_unreadable (e, rows)

let keeper_board_attention_typ =
  Schema.obj "KeeperBoardAttention"
    ~fields:
      [ Schema.field "keepers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_board_attention_keeper_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_board_attention_status.t) -> t.keepers)
      ; Schema.field "errors"
          ~typ:
            (Schema.non_null
               (Schema.list
                  (Schema.non_null keeper_board_attention_read_error_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_board_attention_status.t) ->
            List.map wrap_keeper_board_attention_error t.errors)
      ]

(* A read of one Keeper's records. The caller's private-read right for that
   Keeper is judged before the name is looked at, and a context that supplies
   no judge fails the read instead of listing a Keeper nobody could judge. *)
let read_readable_keeper ?(submit = Domain_pool_ref.submit_io_or_inline) ~name
    (live : live_ctx) keeper read =
  match live.reads_keeper with
  | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
  | Some reads_keeper ->
      if not (reads_keeper keeper) then
        Error
          (Gql_field_error.Forbidden
             "caller is not authorized for this Keeper")
      else if not (Keeper_config.validate_name keeper) then
        Error (Gql_field_error.Failed (Keeper_config.invalid_name_error keeper))
      else Ok (submit ~name read)

(* One Keeper's waiting inventory: the rows the Keeper waits on beside the
   rows no Keeper owns. [source] and [wakeProducer] carry the names the
   dashboard read gives them. *)
let keeper_waiting_row_typ =
  Schema.obj "KeeperWaitingRow"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.keeper_name)
      ; Schema.field "source"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            Server_keeper_waiting_inventory.source_to_string r.source)
      ; Schema.field "waitingOn"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.waiting_on)
      ; Schema.field "what"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.what)
      ; Schema.field "wakeProducer"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            Server_keeper_waiting_inventory.wake_producer_to_string
              r.wake_producer)
      ; Schema.field "since"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.since)
      ; Schema.field "dueAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            r.due_at)
      ; Schema.field "nextAction"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Server_keeper_waiting_inventory.waiting_row) ->
            Server_keeper_waiting_inventory.next_action_to_string r.next_action)
      ]

let keeper_waiting_inventory_typ =
  Schema.obj "KeeperWaitingInventory"
    ~fields:
      [ Schema.field "keeperCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            s.keeper_count)
      ; Schema.field "waitingKeeperCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            s.waiting_keeper_count)
      ; Schema.field "rowCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            List.length s.keeper_rows)
      ; Schema.field "totalRowCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            List.length s.keeper_rows + List.length s.unowned_rows)
      ; Schema.field "oldestAgeSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            s.oldest_age_seconds)
      ; Schema.field "rows"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_waiting_row_typ)))
          ~args:Arg.[]
          ~resolve:
            (fun _ (s : Server_keeper_waiting_inventory.keeper_summary) ->
            s.keeper_rows @ s.unowned_rows)
      ]

(* One Keeper's tool statistics over a window of recent hours. [health] is
   the freshness verdict of the store the numbers come from, and [staleReason]
   is null when the source is not stale. *)
let keeper_tool_stat_typ =
  Schema.obj "KeeperToolStat"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory.tool_stat) -> t.name)
      ; Schema.field "callCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory.tool_stat) -> t.call_count)
      ; Schema.field "successCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory.tool_stat) -> t.success_count)
      ; Schema.field "failureCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory.tool_stat) -> t.failure_count)
      ; Schema.field "avgDurationMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory.tool_stat) -> t.avg_duration_ms)
      ; Schema.field "p95DurationMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory.tool_stat) -> t.p95_duration_ms)
      ; Schema.field "maxDurationMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory.tool_stat) -> t.max_duration_ms)
      ; Schema.field "lastUsedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Trajectory.tool_stat) -> t.last_used_at)
      ]

let keeper_tool_hourly_bucket_typ =
  Schema.obj "KeeperToolHourlyBucket"
    ~fields:
      [ Schema.field "hour"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Trajectory.hourly_bucket) -> b.hour)
      ; Schema.field "callCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Trajectory.hourly_bucket) -> b.call_count)
      ; Schema.field "errorCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Trajectory.hourly_bucket) -> b.error_count)
      ]

let keeper_tool_stats_typ =
  Schema.obj "KeeperToolStats"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.keeper)
      ; Schema.field "windowHours"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.window_hours)
      ; Schema.field "totalEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.total_entries)
      ; Schema.field "health"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.health)
      ; Schema.field "staleReason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) ->
            if String.equal s.stale_reason "" then None
            else Some s.stale_reason)
      ; Schema.field "tools"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_tool_stat_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.tools)
      ; Schema.field "timeline"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_tool_hourly_bucket_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_tool_stats.t) -> s.timeline)
      ]

(* The recent turn records of one Keeper, as far as the fleet screen needs
   them to show how full the context is. *)
type keeper_turn_records =
  { keeper : string
  ; skipped_rows : int
  ; records : Turn_record.t list
  }

let runtime_usage_scope_name = function
  | Runtime_usage_scope.Per_request -> "PER_REQUEST"
  | Runtime_usage_scope.Turn_total -> "TURN_TOTAL"
  | Runtime_usage_scope.Conversation_cumulative -> "CONVERSATION_CUMULATIVE"
  | Runtime_usage_scope.Usage_scope_unavailable -> "UNAVAILABLE"

let turn_usage_scope_typ =
  Schema.enum "TurnUsageScope"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_usage_scope_name v) ~value:v)
         Runtime_usage_scope.all)

let turn_input_provenance_name = function
  | Turn_input_provenance.Measured_request -> "MEASURED_REQUEST"
  | Turn_input_provenance.Context_estimate -> "CONTEXT_ESTIMATE"
  | Turn_input_provenance.Agent_held_context -> "AGENT_HELD_CONTEXT"

let turn_input_provenance_typ =
  Schema.enum "TurnInputProvenance"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (turn_input_provenance_name v) ~value:v)
         Turn_input_provenance.all)

let keeper_turn_record_row_typ =
  Schema.obj "KeeperTurnRecordRow"
    ~fields:
      [ Schema.field "absoluteTurn"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.absolute_turn)
      ; Schema.field "inputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.usage.input_tokens)
      ; Schema.field "usageScope"
          ~typ:(Schema.non_null turn_usage_scope_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.usage.scope)
      ; Schema.field "inputProvenance"
          ~typ:turn_input_provenance_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.usage.input_provenance)
      ; Schema.field "contextWindow"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.context_window)
      ; Schema.field "providerContextWindow"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Turn_record.t) -> r.provider_context_window)
      ]

let keeper_turn_records_typ =
  Schema.obj "KeeperTurnRecords"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_turn_records) -> t.keeper)
      ; Schema.field "skippedRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_turn_records) -> t.skipped_rows)
      ; Schema.field "rows"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_turn_record_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_turn_records) -> t.records)
      ]

(* The checkpoints one Keeper's trace holds. The route is an Admin read: a
   row carries the preview of the last message. No file path leaves the
   server; the sizes are enough for the screen. *)
type keeper_checkpoints =
  { keeper : string
  ; inventory : Keeper_checkpoint_inventory.t
  }

let checkpoint_source_kind_name = function
  | Keeper_checkpoint_inventory.Agent_core_current -> "AGENT_CORE_CURRENT"
  | Keeper_checkpoint_inventory.Agent_core_history -> "AGENT_CORE_HISTORY"

let checkpoint_source_kind_typ =
  Schema.enum "CheckpointSourceKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (checkpoint_source_kind_name v) ~value:v)
         Keeper_checkpoint_inventory.all_of_source_kind)

let checkpoint_status_name = function
  | Keeper_checkpoint_inventory.Available -> "AVAILABLE"
  | Keeper_checkpoint_inventory.Missing -> "MISSING"
  | Keeper_checkpoint_inventory.Unavailable -> "UNAVAILABLE"

let checkpoint_status_typ =
  Schema.enum "CheckpointStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (checkpoint_status_name v) ~value:v)
         Keeper_checkpoint_inventory.all_of_status)

let checkpoint_error_kind_name = function
  | Keeper_checkpoint_inventory.Kind_not_found -> "NOT_FOUND"
  | Keeper_checkpoint_inventory.Kind_superseded_version -> "SUPERSEDED_VERSION"
  | Keeper_checkpoint_inventory.Kind_store_error -> "STORE_ERROR"
  | Keeper_checkpoint_inventory.Kind_parse_error -> "PARSE_ERROR"
  | Keeper_checkpoint_inventory.Kind_io_error -> "IO_ERROR"
  | Keeper_checkpoint_inventory.Kind_agent_core_error -> "AGENT_CORE_ERROR"
  | Keeper_checkpoint_inventory.Kind_objects_invalid -> "OBJECTS_INVALID"

let checkpoint_error_kind_typ =
  Schema.enum "CheckpointErrorKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (checkpoint_error_kind_name v) ~value:v)
         Keeper_checkpoint_inventory.all_of_error_kind)

let checkpoint_size_bytes
    (stat : Keeper_checkpoint_inventory.file_stat option) =
  Option.map
    (fun (s : Keeper_checkpoint_inventory.file_stat) -> s.size_bytes)
    stat

let keeper_checkpoint_summary_typ =
  Schema.obj "KeeperCheckpointSummary"
    ~fields:
      [ Schema.field "snapshotId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.snapshot_id)
      ; Schema.field "sourceKind"
          ~typ:(Schema.non_null checkpoint_source_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.source_kind)
      ; Schema.field "createdAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.created_at)
      ; Schema.field "messageCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.message_count)
      ; Schema.field "systemPromptPresent"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.system_prompt_present)
      ; Schema.field "latestPreview"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            s.latest_preview)
      ; Schema.field "sizeBytes"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_checkpoint_inventory.summary) ->
            checkpoint_size_bytes s.file_stat)
      ]

let keeper_checkpoint_load_error_typ =
  Schema.obj "KeeperCheckpointLoadError"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null checkpoint_status_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ (e : Keeper_checkpoint_store.checkpoint_load_error) ->
            Keeper_checkpoint_inventory.status_of_error e)
      ; Schema.field "kind"
          ~typ:(Schema.non_null checkpoint_error_kind_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ (e : Keeper_checkpoint_store.checkpoint_load_error) ->
            Keeper_checkpoint_inventory.error_kind e)
      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:
            (fun _ (e : Keeper_checkpoint_store.checkpoint_load_error) ->
            Keeper_checkpoint_inventory.error_detail e)
      ]

let keeper_checkpoint_failure_typ =
  Schema.obj "KeeperCheckpointFailure"
    ~fields:
      [ Schema.field "snapshotId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_checkpoint_inventory.unreadable) ->
            f.snapshot_id)
      ; Schema.field "sizeBytes"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_checkpoint_inventory.unreadable) ->
            checkpoint_size_bytes f.file_stat)
      ; Schema.field "error"
          ~typ:(Schema.non_null keeper_checkpoint_load_error_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_checkpoint_inventory.unreadable) ->
            f.error)
      ]

(* An absent canonical is not an error to show: the Keeper has not saved a
   checkpoint yet, so [currentStatus] says MISSING and [currentError] stays
   null, as the route answers. *)
let current_checkpoint_error (inventory : Keeper_checkpoint_inventory.t) =
  match inventory.current with
  | Keeper_checkpoint_inventory.Current_available _ -> None
  | Keeper_checkpoint_inventory.Current_unavailable error -> (
      match Keeper_checkpoint_inventory.error_kind error with
      | Keeper_checkpoint_inventory.Kind_not_found -> None
      | Keeper_checkpoint_inventory.Kind_superseded_version
      | Keeper_checkpoint_inventory.Kind_store_error
      | Keeper_checkpoint_inventory.Kind_parse_error
      | Keeper_checkpoint_inventory.Kind_io_error
      | Keeper_checkpoint_inventory.Kind_agent_core_error
      | Keeper_checkpoint_inventory.Kind_objects_invalid -> Some error)

let keeper_checkpoints_typ =
  Schema.obj "KeeperCheckpoints"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) -> t.keeper)
      ; Schema.field "traceId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            Keeper_id.Trace_id.to_string t.inventory.trace_id)
      ; Schema.field "currentStatus"
          ~typ:(Schema.non_null checkpoint_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            Keeper_checkpoint_inventory.current_status t.inventory.current)
      ; Schema.field "current"
          ~typ:keeper_checkpoint_summary_typ
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            match t.inventory.current with
            | Keeper_checkpoint_inventory.Current_available summary ->
                Some summary
            | Keeper_checkpoint_inventory.Current_unavailable _ -> None)
      ; Schema.field "currentError"
          ~typ:keeper_checkpoint_load_error_typ
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            current_checkpoint_error t.inventory)
      ; Schema.field "history"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_checkpoint_summary_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) -> t.inventory.history)
      ; Schema.field "historyErrors"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_checkpoint_failure_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (t : keeper_checkpoints) ->
            t.inventory.history_errors)
      ]

(* The lightweight index of a Keeper's captured prompts: which turns were
   captured and the size of each block, never the text. The route
   [GET /api/v1/keepers/<name>/prompt-captures] reads the same
   [Keeper_prompt_capture.list_recent]. Both answer to the caller's private
   read of the Keeper, because the index names the memory facts that went into
   a prompt. *)
let prompt_block_destination_name = function
  | Keeper_prompt_capture.System_prompt -> "SYSTEM_PROMPT"
  | Keeper_prompt_capture.Extra_context -> "EXTRA_CONTEXT"

let prompt_block_destination_typ =
  Schema.enum "PromptBlockDestination"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (prompt_block_destination_name v) ~value:v)
         Keeper_prompt_capture.all_of_block_destination)

let prompt_capture_index_block_typ =
  Schema.obj "PromptCaptureIndexBlock"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Keeper_prompt_capture.index_block) ->
            Prompt_block_id.to_string b.ib_id)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Keeper_prompt_capture.index_block) -> b.ib_bytes)
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Keeper_prompt_capture.index_block) ->
            b.ib_sha256)
      ; Schema.field "destination"
          ~typ:(Schema.non_null prompt_block_destination_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Keeper_prompt_capture.index_block) ->
            b.ib_destination)
      ]

let prompt_capture_index_entry_typ =
  Schema.obj "PromptCaptureIndexEntry"
    ~fields:
      [ Schema.field "turnRef"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            Ids.Turn_ref.to_string e.ie_turn_ref)
      ; Schema.field "traceId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_trace_id)
      ; Schema.field "absoluteTurn"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_absolute_turn)
      ; Schema.field "capturedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_captured_at)
      ; Schema.field "blocks"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null prompt_capture_index_block_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_blocks)
      ; Schema.field "ordinaryMemoryIds"
          ~typ:(Schema.list (Schema.non_null Schema.string))
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_ordinary_memory_ids)
      ; Schema.field "totalBlockBytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_total_block_bytes)
      ; Schema.field "assembledBytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_assembled_bytes)
      ; Schema.field "hasAssembled"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_has_assembled)
      ; Schema.field "systemPromptBytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_system_prompt_bytes)
      ; Schema.field "hasSystemPrompt"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_has_system_prompt)
      ]

let prompt_capture_index_typ =
  Schema.obj "PromptCaptureIndex"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_prompt_capture.index_page) -> p.ip_keeper)
      ; Schema.field "skippedRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_prompt_capture.index_page) ->
            p.ip_skipped_rows)
      ; Schema.field "entries"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null prompt_capture_index_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_prompt_capture.index_page) ->
            p.ip_entries)
      ]

(* The runtime.toml the server reads now: where it is, the revision a save must
   name, and its text. [Runtime.load_config_observation] reads all three from one
   read, so the revision belongs to exactly that text. *)
let runtime_config_raw_typ =
  Schema.obj "RuntimeConfigRaw"
    ~fields:
      [ Schema.field "path"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Runtime.config_observation) -> o.path)
      ; Schema.field "sourceRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Runtime.config_observation) ->
            Runtime.config_source_revision_to_string o.source_revision)
      ; Schema.field "sourceText"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Runtime.config_observation) -> o.source_text)
      ]

(* The window of one Keeper's newest metrics rows. The TUI trace screen reads
   the turn points and the counters; the chart payloads the dashboard carries
   (usage, prompt, runtime, telemetry) stay on the REST route. *)
type keeper_metrics =
  { keeper : string
  ; metrics : Keeper_metrics_window.read
  }

let keeper_cycle_channel_name = function
  | Keeper_world_observation.Reactive -> "REACTIVE"
  | Keeper_world_observation.Scheduled_autonomous -> "SCHEDULED_AUTONOMOUS"

let keeper_cycle_channel_typ =
  Schema.enum "KeeperCycleChannel"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (keeper_cycle_channel_name v) ~value:v)
         [ Keeper_world_observation.Reactive
         ; Keeper_world_observation.Scheduled_autonomous
         ])

let keeper_metrics_point_typ =
  Schema.obj "KeeperMetricsPoint"
    ~fields:
      [ Schema.field "tsUnix"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.ts_unix)
      ; Schema.field "traceId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.trace_id)
      ; Schema.field "channel"
          ~typ:(Schema.non_null keeper_cycle_channel_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.channel)
      ; Schema.field "latencyMs"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.latency_ms)
      ; Schema.field "costUsd"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.cost_usd)
      ; Schema.field "workKind"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.work_kind)
      ; Schema.field "toolCallCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) ->
            p.tool_call_count)
      ; Schema.field "toolsUsed"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) -> p.tools_used)
      ; Schema.field "messageCount"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_metrics_window.turn_point) ->
            p.message_count)
      ]

let keeper_metrics_tool_count_typ =
  Schema.obj "KeeperMetricsToolCount"
    ~fields:
      [ Schema.field "tool"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((tool, _) : string * int) -> tool)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, count) : string * int) -> count)
      ]

let keeper_metrics_summary_typ =
  Schema.obj "KeeperMetricsSummary"
    ~fields:
      [ Schema.field "samplePoints"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) -> s.sample_points)
      ; Schema.field "turnPoints"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) -> s.turn_points)
      ; Schema.field "heartbeatPoints"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) ->
            s.heartbeat_points)
      ; Schema.field "proactivePoints"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) ->
            s.proactive_points)
      ; Schema.field "toolCallCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) ->
            s.tool_call_count)
      ; Schema.field "topTools"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_metrics_tool_count_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Keeper_metrics_window.summary) -> s.top_tools)
      ]

let keeper_metrics_typ =
  Schema.obj "KeeperMetrics"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.keeper)
      ; Schema.field "summary"
          ~typ:(Schema.non_null keeper_metrics_summary_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.metrics.window.summary)
      ; Schema.field "series"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_metrics_point_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.metrics.window.series)
      ; Schema.field "scannedRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.metrics.scanned_rows)
      ; Schema.field "skippedRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : keeper_metrics) -> m.metrics.skipped_rows)
      ]

let runtime_defaults_snapshot_typ =
  Schema.obj "RuntimeDefaultsSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_defaults_snapshot) -> s.rd_generated_at)
      ; Schema.field "configPath"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_defaults_snapshot) -> s.rd_config_path)
      ; Schema.field "defaultRuntimeId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_defaults_snapshot) ->
            s.rd_default_runtime_id)
      ; Schema.field "defaultModel"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_defaults_snapshot) -> s.rd_default_model)
      ; Schema.field "defaultMaxContext"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_defaults_snapshot) ->
            s.rd_default_max_context)
      ; Schema.field "runtimes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_default_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_defaults_snapshot) -> s.rd_runtimes)
      ; Schema.field "media"
          ~typ:(Schema.non_null runtime_media_overrides_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_defaults_snapshot) -> s.rd_media)
      ]

(* ------------------------------------------------------------------------- *)
(* Runtime resolved                                                          *)
(*                                                                           *)
(* What the Runtime screen reads from [/api/v1/runtime/resolved]: each       *)
(* runtime's credential, admission and standing, and the lanes. The REST     *)
(* builder reads each runtime's fields from                                  *)
(* [Runtime_resolved_view.runtime_of] and its lanes from the same            *)
(* [Runtime_dispatch_lanes].                                                 *)
(* ------------------------------------------------------------------------- *)

let runtime_transport_name = function
  | Runtime_resolved_view.Http -> "HTTP"
  | Runtime_resolved_view.Cli -> "CLI"

let runtime_transport_typ =
  Schema.enum "RuntimeTransport"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_transport_name v) ~value:v)
         Runtime_resolved_view.all_of_transport)

let runtime_credential_state_name = function
  | Runtime_credential_state.Configured -> "CONFIGURED"
  | Runtime_credential_state.Not_required -> "NOT_REQUIRED"
  | Runtime_credential_state.Client_managed -> "CLIENT_MANAGED"
  | Runtime_credential_state.Person_scoped -> "PERSON_SCOPED"
  | Runtime_credential_state.Missing -> "MISSING"
  | Runtime_credential_state.Unconfigured -> "UNCONFIGURED"

let runtime_credential_state_typ =
  Schema.enum "RuntimeCredentialState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_credential_state_name v) ~value:v)
         Runtime_credential_state.all)

let runtime_admission_scope_name = function
  | Runtime_admission.Endpoint_credential -> "ENDPOINT_CREDENTIAL"
  | Runtime_admission.Admission_account -> "ADMISSION_ACCOUNT"

let runtime_admission_scope_typ =
  Schema.enum "RuntimeAdmissionScope"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_admission_scope_name v) ~value:v)
         Runtime_admission.all_of_scope)

let runtime_standing_state_name = function
  | Runtime_standing_laws.Blocked_account -> "BLOCKED_ACCOUNT"
  | Runtime_standing_laws.Deferred -> "DEFERRED"
  | Runtime_standing_laws.Blocked -> "BLOCKED"
  | Runtime_standing_laws.Verified -> "VERIFIED"
  | Runtime_standing_laws.Unverified -> "UNVERIFIED"

let runtime_standing_state_typ =
  Schema.enum "RuntimeStandingState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_standing_state_name v) ~value:v)
         Runtime_standing_laws.all_states)

let runtime_standing_cause_name = function
  | Runtime_standing_laws.Cause_rate -> "RATE"
  | Runtime_standing_laws.Cause_window -> "WINDOW"
  | Runtime_standing_laws.Cause_payment -> "PAYMENT"
  | Runtime_standing_laws.Cause_credential -> "CREDENTIAL"
  | Runtime_standing_laws.Cause_provider -> "PROVIDER"
  | Runtime_standing_laws.Cause_connection -> "CONNECTION"
  | Runtime_standing_laws.Cause_request -> "REQUEST"
  | Runtime_standing_laws.Cause_key_missing -> "KEY_MISSING"

let runtime_standing_cause_typ =
  Schema.enum "RuntimeStandingCause"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_standing_cause_name v) ~value:v)
         Runtime_standing_laws.all_causes)

let runtime_standing_until_by_name = function
  | Runtime_standing_laws.By_provider -> "PROVIDER"
  | Runtime_standing_laws.By_masc -> "MASC"

let runtime_standing_until_by_typ =
  Schema.enum "RuntimeStandingUntilBy"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_standing_until_by_name v) ~value:v)
         Runtime_standing_laws.all_until_bys)

(* The end of a rest and who set it travel as one object: a time without a
   setter, or a setter without a time, is not an answer. *)
let runtime_standing_until_typ =
  Schema.obj "RuntimeStandingUntil"
    ~fields:
      [ Schema.field "at"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ ((at, _) : float * Runtime_standing_laws.until_by) -> at)
      ; Schema.field "by"
          ~typ:(Schema.non_null runtime_standing_until_by_typ)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, by) : float * Runtime_standing_laws.until_by) -> by)
      ]

let runtime_standing_typ =
  Schema.obj "RuntimeStanding"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null runtime_standing_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_standing.standing) ->
            s.Runtime_standing_laws.st_state)
      ; Schema.field "cause"
          ~typ:runtime_standing_cause_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_standing.standing) ->
            s.Runtime_standing_laws.st_cause)
      ; Schema.field "until"
          ~typ:runtime_standing_until_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_standing.standing) ->
            s.Runtime_standing_laws.st_until)
      ]

let runtime_admission_slots_typ =
  Schema.obj "RuntimeAdmissionSlots"
    ~fields:
      [ Schema.field "maxSlots"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_admission.slots) -> s.max_slots)
      ; Schema.field "active"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_admission.slots) -> s.active)
      ; Schema.field "available"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_admission.slots) -> s.available)
      ; Schema.field "queueLength"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_admission.slots) -> s.queue_length)
      ]

let runtime_admission_typ =
  Schema.obj "RuntimeAdmission"
    ~fields:
      [ Schema.field "scope"
          ~typ:(Schema.non_null runtime_admission_scope_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_admission.t) -> a.scope)
      ; Schema.field "declaredMax"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_admission.t) -> a.declared_max)
      ; Schema.field "enforcedForRuntime"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_admission.t) -> a.enforced_for_runtime)
      ; Schema.field "slots"
          ~typ:runtime_admission_slots_typ
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_admission.t) -> a.slots)
      ]

type runtime_quota_rest_cause =
  | Runtime_quota_payment_refused
  | Runtime_quota_provider_quota_refused
  | Runtime_quota_usage_read
[@@deriving enumerate]

let runtime_quota_rest_cause = function
  | Runtime_quota_window.Refused Runtime_quota_window.Payment_refused ->
      Runtime_quota_payment_refused
  | Runtime_quota_window.Refused Runtime_quota_window.Provider_quota_refused ->
      Runtime_quota_provider_quota_refused
  | Runtime_quota_window.Usage_read -> Runtime_quota_usage_read

let runtime_quota_rest_cause_name = function
  | Runtime_quota_payment_refused -> "PAYMENT_REFUSED"
  | Runtime_quota_provider_quota_refused -> "PROVIDER_QUOTA_REFUSED"
  | Runtime_quota_usage_read -> "USAGE_READ"

let runtime_quota_rest_cause_typ =
  Schema.enum "RuntimeQuotaRestCause"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_quota_rest_cause_name v) ~value:v)
         all_of_runtime_quota_rest_cause)

let runtime_quota_rest_typ =
  Schema.obj "RuntimeQuotaRest"
    ~fields:
      [ Schema.field "cause"
          ~typ:(Schema.non_null runtime_quota_rest_cause_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_quota_window.spent) ->
            runtime_quota_rest_cause s.cause)
      ; Schema.field "resetStated"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_quota_window.spent) ->
            match s.rest with
            | Runtime_quota_window.Reset_stated _ -> true
            | Runtime_quota_window.Observed_until _ -> false)
      ; Schema.field "until"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_quota_window.spent) ->
            match s.rest with
            | Runtime_quota_window.Reset_stated at
            | Runtime_quota_window.Observed_until at -> at)
      ]

type runtime_attempt_failure =
  | Runtime_attempt_server_error
  | Runtime_attempt_provider_capacity
  | Runtime_attempt_network_transient
  | Runtime_attempt_provider_timeout
[@@deriving enumerate]

let runtime_attempt_failure = function
  | Runtime_candidate_backpressure.Server_error -> Runtime_attempt_server_error
  | Runtime_candidate_backpressure.Provider_capacity ->
      Runtime_attempt_provider_capacity
  | Runtime_candidate_backpressure.Network_transient ->
      Runtime_attempt_network_transient
  | Runtime_candidate_backpressure.Provider_timeout ->
      Runtime_attempt_provider_timeout

let runtime_attempt_failure_name = function
  | Runtime_attempt_server_error -> "SERVER_ERROR"
  | Runtime_attempt_provider_capacity -> "PROVIDER_CAPACITY"
  | Runtime_attempt_network_transient -> "NETWORK_TRANSIENT"
  | Runtime_attempt_provider_timeout -> "PROVIDER_TIMEOUT"

let runtime_attempt_failure_typ =
  Schema.enum "RuntimeAttemptFailure"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_attempt_failure_name v) ~value:v)
         all_of_runtime_attempt_failure)

let runtime_failed_attempt_typ =
  Schema.obj "RuntimeFailedAttempt"
    ~fields:
      [ Schema.field "notedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _
            (Runtime_candidate_backpressure.Failed_attempt
               { noted_at; failure = _; recorded_by = _ }) ->
            noted_at)
      ; Schema.field "failure"
          ~typ:(Schema.non_null runtime_attempt_failure_typ)
          ~args:Arg.[]
          ~resolve:(fun _
            (Runtime_candidate_backpressure.Failed_attempt
               { noted_at = _; failure; recorded_by = _ }) ->
            runtime_attempt_failure failure)
      ; Schema.field "recordedBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _
            (Runtime_candidate_backpressure.Failed_attempt
               { noted_at = _; failure = _; recorded_by }) ->
            Runtime_candidate_backpressure.recorder_keeper_name recorded_by)
      ]

let runtime_resolved_runtime_typ =
  Schema.obj "RuntimeResolvedRuntime"
    ~fields:
      (* Not [id]: Relay keys a store record by any [id] it reads, and a
         runtime name is not a global [Node] id. *)
      [ Schema.field "runtimeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.runtime_id)
      ; Schema.field "provider"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.provider)
      ; Schema.field "providerId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.provider_id)
      ; Schema.field "model"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.model)
      ; Schema.field "modelTableId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.model_table_id)
      ; Schema.field "declaredReasoningEffort"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.declared_reasoning_effort)
      ; Schema.field "transport"
          ~typ:(Schema.non_null runtime_transport_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.transport)
      ; Schema.field "isLocal"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.is_local)
      ; Schema.field "credentialState"
          ~typ:(Schema.non_null runtime_credential_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.credential_state)
      ; Schema.field "supportsImageInput"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.supports_image_input)
      ; Schema.field "supportsImageOutput"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.supports_image_output)
      ; Schema.field "standing"
          ~typ:(Schema.non_null runtime_standing_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.standing)
      ; Schema.field "admission"
          ~typ:runtime_admission_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.admission)
      ; Schema.field "effectiveMaxContext"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.effective_max_context)
      ; Schema.field "maxContextSource"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            Runtime_instance.max_context_source_to_string r.max_context_source)
      ; Schema.field "maxOutputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.max_output_tokens)
      ; Schema.field "isDefault"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.is_default)
      ; Schema.field "lastAnsweredAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            Option.map
              (fun (a : Runtime_candidate_backpressure.answered) -> a.at)
              r.last_answered)
      ; Schema.field "quotaRest"
          ~typ:runtime_quota_rest_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.quota_rest)
      ; Schema.field "failedAttempt"
          ~typ:runtime_failed_attempt_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.failed_attempt)
      ]

let runtime_lane_order_name = function
  | Runtime_resolved_view.Fixed -> "FIXED"
  | Runtime_resolved_view.Spread_by_keeper -> "SPREAD_BY_KEEPER"
;;

let runtime_lane_order_typ =
  Schema.enum "RuntimeLaneOrder"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_lane_order_name v) ~value:v)
         Runtime_resolved_view.all_of_lane_order)

let runtime_resolved_lane_typ =
  Schema.obj "RuntimeResolvedLane"
    ~fields:
      [ Schema.field "laneId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.lane) -> l.lane_id)
      ; Schema.field "runtimeIds"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.lane) -> l.runtime_ids)
      ; Schema.field "declared"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.lane) ->
            match l.origin with
            | Runtime_dispatch_lanes.Declared -> true
            | Runtime_dispatch_lanes.From_assignment -> false)
      ; Schema.field "order"
          ~typ:(Schema.non_null runtime_lane_order_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.lane) -> l.order)
      ]

let runtime_exact_lane_typ =
  Schema.obj "RuntimeExactLane"
    ~fields:
      [ Schema.field "laneId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.exact_lane) ->
            l.exact_lane_id)
      ; Schema.field "runtimeIds"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.exact_lane) ->
            l.exact_runtime_ids)
      ]

let runtime_exact_lanes_read_typ =
  Schema.obj "RuntimeExactLanesRead"
    ~fields:
      [ Schema.field "lanes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_exact_lane_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (lanes : Runtime_resolved_view.exact_lane list) ->
            lanes)
      ]

let runtime_exact_lanes_unavailable_typ =
  Schema.obj "RuntimeExactLanesUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let runtime_exact_lanes_result_typ :
    (ctx, [ `RuntimeExactLanesResult ]) Schema.abstract_typ =
  Schema.union "RuntimeExactLanesResult"

let exact_lanes_as_read =
  Schema.add_type runtime_exact_lanes_result_typ runtime_exact_lanes_read_typ

let exact_lanes_as_unavailable =
  Schema.add_type runtime_exact_lanes_result_typ
    runtime_exact_lanes_unavailable_typ

let wrap_runtime_exact_lanes = function
  | Runtime_resolved_view.Exact_lanes_read lanes -> exact_lanes_as_read lanes
  | Runtime_resolved_view.Exact_lanes_unavailable reason ->
      exact_lanes_as_unavailable reason

type runtime_assignment_source =
  | Runtime_assignment_explicit
  | Runtime_assignment_default
[@@deriving enumerate]

let runtime_assignment_source = function
  | Runtime_dispatch_lanes.Explicit -> Runtime_assignment_explicit
  | Runtime_dispatch_lanes.Default -> Runtime_assignment_default

let runtime_assignment_source_name = function
  | Runtime_assignment_explicit -> "EXPLICIT"
  | Runtime_assignment_default -> "DEFAULT"

let runtime_assignment_source_typ =
  Schema.enum "RuntimeAssignmentSource"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_assignment_source_name v) ~value:v)
         all_of_runtime_assignment_source)

let runtime_assignment_lane_typ =
  Schema.obj "RuntimeAssignmentLane"
    ~fields:
      [ Schema.field "laneId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (lane_id : string) -> lane_id)
      ]

let runtime_assignment_unavailable_typ =
  Schema.obj "RuntimeAssignmentUnavailable"
    ~fields:
      [ Schema.field "runtimeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime.missing_catalog_model) -> m.runtime_id)
      ; Schema.field "message"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime.missing_catalog_model) ->
            "Capability catalog entry unavailable: "
            ^ Runtime.missing_catalog_model_to_string m)
      ; Schema.field "providerId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime.missing_catalog_model) -> m.provider_id)
      ; Schema.field "providerLabel"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime.missing_catalog_model) ->
            m.provider_label)
      ; Schema.field "modelId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime.missing_catalog_model) -> m.model_id)
      ]

let runtime_assignment_missing_typ =
  Schema.obj "RuntimeAssignmentMissing"
    ~fields:
      [ Schema.field "missing"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let runtime_assignment_resolution_typ :
    (ctx, [ `RuntimeAssignmentResolution ]) Schema.abstract_typ =
  Schema.union "RuntimeAssignmentResolution"

let assignment_as_lane =
  Schema.add_type runtime_assignment_resolution_typ runtime_assignment_lane_typ

let assignment_as_unavailable =
  Schema.add_type runtime_assignment_resolution_typ
    runtime_assignment_unavailable_typ

let assignment_as_missing =
  Schema.add_type runtime_assignment_resolution_typ
    runtime_assignment_missing_typ

let wrap_assignment_resolution = function
  | Runtime_resolved_view.Assignment_lane lane_id -> assignment_as_lane lane_id
  | Runtime_resolved_view.Assignment_unavailable missing ->
      assignment_as_unavailable missing
  | Runtime_resolved_view.Assignment_missing -> assignment_as_missing ()

let runtime_keeper_assignment_typ =
  Schema.obj "RuntimeKeeperAssignment"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_resolved_view.assignment) -> a.keeper)
      ; Schema.field "assignmentSource"
          ~typ:(Schema.non_null runtime_assignment_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_resolved_view.assignment) ->
            runtime_assignment_source a.assignment_source)
      ; Schema.field "resolved"
          ~typ:(Schema.non_null runtime_assignment_resolution_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_resolved_view.assignment) ->
            wrap_assignment_resolution a.resolved)
      ]

type runtime_resolved_snapshot =
  { rr_generated_at : string
  ; rr_view : Runtime_resolved_view.t
  }

let runtime_resolved_typ =
  Schema.obj "RuntimeResolved"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_generated_at)
      ; Schema.field "configPath"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_view.config_path)
      ; Schema.field "defaultRoute"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_view.default_route)
      ; Schema.field "spareLane"
          ~doc:"[runtime].spare: the lane an operator Keeper's walk goes on into after its own candidates."
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_view.spare_lane)
      ; Schema.field "defaultRuntime"
          ~typ:runtime_resolved_runtime_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) ->
            s.rr_view.default_runtime)
      ; Schema.field "runtimes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_resolved_runtime_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_view.runtimes)
      ; Schema.field "lanes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_resolved_lane_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_view.lanes)
      ; Schema.field "media"
          ~typ:(Schema.non_null runtime_media_overrides_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_view.media)
      ; Schema.field "exactLanes"
          ~typ:(Schema.non_null runtime_exact_lanes_result_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) ->
            wrap_runtime_exact_lanes s.rr_view.exact_lanes)
      ; Schema.field "assignments"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_keeper_assignment_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) ->
            s.rr_view.assignments)
      ]

(* ------------------------------------------------------------------------- *)
(* Person integrations (Query.personIntegrations)                            *)
(*                                                                           *)
(* What the Keeper editor and the Integrations tab read from                 *)
(* [/api/v1/auth/integrations]: each integration a person may connect, the   *)
(* models withheld from it and whether the runtime calls it. The caller must *)
(* manage providers of their own, as the REST route requires.                *)
(* ------------------------------------------------------------------------- *)

let person_connect_name = function
  | Person_integrations_view.Login -> "LOGIN"
  | Person_integrations_view.Key -> "KEY"

let person_connect_typ =
  Schema.enum "PersonConnectMethod"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (person_connect_name v) ~value:v)
         Person_integrations_view.all_connect)

let person_refusal_name = function
  | Person_integrations_view.Native_unpublished -> "NATIVE_UNPUBLISHED"
  | Person_integrations_view.Native_tools_reach_other_homes ->
      "NATIVE_TOOLS_REACH_OTHER_HOMES"
  | Person_integrations_view.Native_tools_reach_person_homes ->
      "NATIVE_TOOLS_REACH_PERSON_HOMES"
  | Person_integrations_view.Person_homes_unread -> "PERSON_HOMES_UNREAD"

let person_refusal_typ =
  Schema.enum "PersonIntegrationRefusal"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (person_refusal_name v) ~value:v)
         Person_integrations_view.all_refusal)

let person_withheld_reason_name = function
  | Person_integrations_view.Model_undeclared -> "MODEL_UNDECLARED"
  | Person_integrations_view.Runtime_declaration_invalid ->
      "RUNTIME_DECLARATION_INVALID"
  | Person_integrations_view.Missing_credential -> "MISSING_CREDENTIAL"
  | Person_integrations_view.Invalid_credential -> "INVALID_CREDENTIAL"
  | Person_integrations_view.Unsupported_runtime -> "UNSUPPORTED_RUNTIME"
  | Person_integrations_view.Tools_not_declared -> "TOOLS_NOT_DECLARED"
  | Person_integrations_view.Invalid_configuration -> "INVALID_CONFIGURATION"
  | Person_integrations_view.Client_not_authenticated ->
      "CLIENT_NOT_AUTHENTICATED"
  | Person_integrations_view.Client_not_started -> "CLIENT_NOT_STARTED"
  | Person_integrations_view.Account_not_authorized ->
      "ACCOUNT_NOT_AUTHORIZED"

let person_withheld_reason_typ =
  Schema.enum "PersonWithheldReason"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (person_withheld_reason_name v) ~value:v)
         Person_integrations_view.all_reason)

let person_withheld_model_typ =
  Schema.obj "PersonWithheldModel"
    ~fields:
      [ Schema.field "model"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Person_integrations_view.withheld_model) ->
            w.Person_integrations_view.model)
      ; Schema.field "reason"
          ~typ:(Schema.non_null person_withheld_reason_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Person_integrations_view.withheld_model) ->
            w.Person_integrations_view.reason)
      ]

let person_calls_typ : (ctx, [ `PersonIntegrationCalls ]) Schema.abstract_typ =
  Schema.union "PersonIntegrationCalls"

let person_calls_as_allowed =
  Schema.add_type person_calls_typ
    (Schema.obj "PersonIntegrationCallsAllowed"
       ~fields:
         [ Schema.field "allowed"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let person_calls_as_refused =
  Schema.add_type person_calls_typ
    (Schema.obj "PersonIntegrationCallsRefused"
       ~fields:
         [ Schema.field "refusal"
             ~typ:(Schema.non_null person_refusal_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (refusal : Person_integrations_view.refusal) ->
               refusal)
         ])

let person_integration_typ =
  Schema.obj "PersonIntegration"
    ~fields:
      [ Schema.field "integrationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            i.Person_integrations_view.integration_id)
      ; Schema.field "displayName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            i.Person_integrations_view.display_name)
      ; Schema.field "connect"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null person_connect_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            i.Person_integrations_view.connect)
      ; Schema.field "models"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            i.Person_integrations_view.models)
      ; Schema.field "withheld"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null person_withheld_model_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            i.Person_integrations_view.withheld)
      ; Schema.field "calls"
          ~typ:(Schema.non_null person_calls_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            match i.Person_integrations_view.calls with
            | Person_integrations_view.Allowed -> person_calls_as_allowed ()
            | Person_integrations_view.Refused refusal ->
                person_calls_as_refused refusal)
      ]

let personal_keeper_readers_name = function
  | Authz_keeper_event.Owner_only -> "OWNER_ONLY"
  | Authz_keeper_event.Shared_pool -> "SHARED_POOL"

let personal_keeper_readers_typ =
  Schema.enum "PersonalKeeperReaders"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (personal_keeper_readers_name v) ~value:v)
         [ Authz_keeper_event.Owner_only; Authz_keeper_event.Shared_pool ])

let personal_keeper_typ =
  Schema.obj "PersonalKeeper"
    ~fields:
      [ Schema.field "keeperId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Personal_keepers_view.keeper) ->
            k.Personal_keepers_view.keeper_id)
      ; Schema.field "engineName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Personal_keepers_view.keeper) ->
            k.Personal_keepers_view.engine_name)
      ; Schema.field "runtimeId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (k : Personal_keepers_view.keeper) ->
            k.Personal_keepers_view.runtime_id)
      ; Schema.field "readers"
          ~typ:(Schema.non_null personal_keeper_readers_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Personal_keepers_view.keeper) ->
            k.Personal_keepers_view.readers)
      ]

(* ------------------------------------------------------------------------- *)
(* Query.runtimeAccounts                                                     *)
(* ------------------------------------------------------------------------- *)

(* The operator's accounts as [Runtime_accounts_view] holds them: where each
   credential lives, the runtimes on it, what its provider reported about
   its usage windows, and its standing. Every sum with a payload is a union
   of objects. A variant without a payload cannot be an object, so it takes
   a field that says what it is: the time an account has been silent since,
   or an enum of the payload-free alternatives. *)

let usage_source_name = function
  | Runtime_provider_usage_window.Claude_code_rate_limit_event ->
      "CLAUDE_CODE_RATE_LIMIT_EVENT"
  | Runtime_provider_usage_window.Codex_account_rate_limits_updated ->
      "CODEX_ACCOUNT_RATE_LIMITS_UPDATED"
  | Runtime_provider_usage_window.Codex_account_rate_limits_read ->
      "CODEX_ACCOUNT_RATE_LIMITS_READ"
  | Runtime_provider_usage_window.Openrouter_key_read -> "OPENROUTER_KEY_READ"
  | Runtime_provider_usage_window.Openrouter_credits_read ->
      "OPENROUTER_CREDITS_READ"
  | Runtime_provider_usage_window.Zai_quota_limit_read -> "ZAI_QUOTA_LIMIT_READ"
  | Runtime_provider_usage_window.Kimi_coding_usages_read ->
      "KIMI_CODING_USAGES_READ"
  | Runtime_provider_usage_window.Ollama_balance_read -> "OLLAMA_BALANCE_READ"
  | Runtime_provider_usage_window.Deepseek_balance_read ->
      "DEEPSEEK_BALANCE_READ"
  | Runtime_provider_usage_window.Antigravity_usage_read ->
      "ANTIGRAVITY_USAGE_READ"
  | Runtime_provider_usage_window.Muse_usage_read -> "MUSE_USAGE_READ"
  | Runtime_provider_usage_window.Opencode_go_usage_read ->
      "OPENCODE_GO_USAGE_READ"

let usage_source_typ =
  Schema.enum "UsageSource"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (usage_source_name v) ~value:v)
         Runtime_provider_usage_window.all_of_source)

let usage_window_role_name = function
  | Runtime_provider_usage_window.Gates_model_calls -> "GATES_MODEL_CALLS"
  | Runtime_provider_usage_window.Counts_other_use -> "COUNTS_OTHER_USE"
  | Runtime_provider_usage_window.Unclassified_limit -> "UNCLASSIFIED_LIMIT"

let usage_window_role_typ =
  Schema.enum "UsageWindowRole"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (usage_window_role_name v) ~value:v)
         Runtime_provider_usage_window.all_of_window_role)

(* A union member's field that shares a response key with another member's
   must have the same type, or a query that selects both is refused:
   [fraction] and [percent] differ in name for that reason.

   The two windows a provider names by their length. A window that states
   some other length, or only a label, is the other two members of the union. *)
type usage_window_name =
  | Uwn_five_hour
  | Uwn_seven_day
[@@deriving enumerate]

let usage_window_name_name = function
  | Uwn_five_hour -> "FIVE_HOUR"
  | Uwn_seven_day -> "SEVEN_DAY"

let usage_window_name_typ =
  Schema.enum "UsageWindowName"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (usage_window_name_name v) ~value:v)
         all_of_usage_window_name)

let usage_window_kind_typ : (ctx, [ `UsageWindowKind ]) Schema.abstract_typ =
  Schema.union "UsageWindowKind"

let usage_window_kind_as_label =
  Schema.add_type usage_window_kind_typ
    (Schema.obj "UsageWindowKindLabel"
       ~fields:
         [ Schema.field "label"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (label : string) -> label)
         ])

let usage_window_kind_as_minutes =
  Schema.add_type usage_window_kind_typ
    (Schema.obj "UsageWindowKindMinutes"
       ~fields:
         [ Schema.field "minutes"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~resolve:(fun _ (minutes : int) -> minutes)
         ])

let usage_window_kind_as_named =
  Schema.add_type usage_window_kind_typ
    (Schema.obj "UsageWindowKindNamed"
       ~fields:
         [ Schema.field "name"
             ~typ:(Schema.non_null usage_window_name_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (name : usage_window_name) -> name)
         ])

(* A balance the provider states without an amount, or takes back. Neither
   has a payload, so the two share one member that names which it is. *)
type usage_credit_mark =
  | Ucm_unlimited
  | Ucm_retracted
[@@deriving enumerate]

let usage_credit_mark_name = function
  | Ucm_unlimited -> "UNLIMITED"
  | Ucm_retracted -> "RETRACTED"

let usage_credit_mark_typ =
  Schema.enum "UsageCreditMark"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (usage_credit_mark_name v) ~value:v)
         all_of_usage_credit_mark)

let usage_utilization_typ : (ctx, [ `UsageUtilization ]) Schema.abstract_typ =
  Schema.union "UsageUtilization"

let usage_utilization_as_credit_balance =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationCreditBalance"
       ~fields:
         [ Schema.field "currency"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ ((currency, _, _) : string * float option * float) ->
               currency)
         ; Schema.field "total" ~typ:Schema.float ~args:Arg.[]
             ~resolve:(fun _ ((_, total, _) : string * float option * float) ->
               total)
         ; Schema.field "remaining"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ ((_, _, remaining) : string * float option * float) ->
               remaining)
         ])

let usage_utilization_as_credit_mark =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationCreditMark"
       ~fields:
         [ Schema.field "mark"
             ~typ:(Schema.non_null usage_credit_mark_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (mark : usage_credit_mark) -> mark)
         ])

let usage_utilization_as_credit_overage =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationCreditOverage"
       ~fields:
         [ Schema.field "inUse"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ (in_use : bool) -> in_use)
         ])

let usage_utilization_as_fraction =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationFraction"
       ~fields:
         [ Schema.field "fraction"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ (fraction : float) -> fraction)
         ])

let usage_utilization_as_percent =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationPercent"
       ~fields:
         [ Schema.field "percent"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~resolve:(fun _ (percent : int) -> percent)
         ])

let usage_utilization_as_usd =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationUsd"
       ~fields:
         [ Schema.field "used"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ ((used, _) : float * float option) -> used)
         ; Schema.field "limit" ~typ:Schema.float ~args:Arg.[]
             ~resolve:(fun _ ((_, limit) : float * float option) -> limit)
         ])

let usage_window_kind_of (kind : Runtime_provider_usage_window.window_kind) =
  match kind with
  | Runtime_provider_usage_window.Five_hour ->
      usage_window_kind_as_named Uwn_five_hour
  | Runtime_provider_usage_window.Seven_day ->
      usage_window_kind_as_named Uwn_seven_day
  | Runtime_provider_usage_window.Duration_minutes minutes ->
      usage_window_kind_as_minutes
        (Runtime_provider_usage_window.Positive_minutes.to_int minutes)
  | Runtime_provider_usage_window.Provider_label label ->
      usage_window_kind_as_label label

let usage_utilization_of (u : Runtime_provider_usage_window.utilization) =
  match u with
  | Runtime_provider_usage_window.Fraction value ->
      usage_utilization_as_fraction value
  | Runtime_provider_usage_window.Percent value ->
      usage_utilization_as_percent value
  | Runtime_provider_usage_window.Usd { used; limit } ->
      usage_utilization_as_usd (used, limit)
  | Runtime_provider_usage_window.Credit_balance { currency; total; remaining } ->
      usage_utilization_as_credit_balance (currency, total, remaining)
  | Runtime_provider_usage_window.Credit_unlimited ->
      usage_utilization_as_credit_mark Ucm_unlimited
  | Runtime_provider_usage_window.Credit_overage { in_use } ->
      usage_utilization_as_credit_overage in_use
  | Runtime_provider_usage_window.Credit_retracted ->
      usage_utilization_as_credit_mark Ucm_retracted

let usage_model_group_typ =
  Schema.obj "UsageModelGroup"
    ~fields:
      [ Schema.field "index" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
          ~resolve:(fun _ (g : Runtime_provider_usage_window.Model_group.t) -> g.index)
      ; Schema.field "count" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
          ~resolve:(fun _ (g : Runtime_provider_usage_window.Model_group.t) -> g.count)
      ]

let usage_window_typ =
  Schema.obj "UsageWindow"
    ~fields:
      [ Schema.field "limitId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            r.Runtime_provider_usage_window.window
              .Runtime_provider_usage_window.limit_id)
      ; Schema.field "modelGroup" ~typ:usage_model_group_typ ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) -> r.window.model_group)
      ; Schema.field "window"
          ~typ:(Schema.non_null usage_window_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            usage_window_kind_of
              r.Runtime_provider_usage_window.window
                .Runtime_provider_usage_window.kind)
      ; Schema.field "utilization"
          ~typ:(Schema.non_null usage_utilization_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            usage_utilization_of
              r.Runtime_provider_usage_window.window
                .Runtime_provider_usage_window.utilization)
      ; Schema.field "resetsAt" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            Option.map float_of_int
              r.Runtime_provider_usage_window.window
                .Runtime_provider_usage_window.resets_at)
      ; Schema.field "observedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            r.Runtime_provider_usage_window.observed_at)
      ; Schema.field "source"
          ~typ:(Schema.non_null usage_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            r.Runtime_provider_usage_window.source)
      ; Schema.field "role"
          ~typ:(Schema.non_null usage_window_role_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            r.Runtime_provider_usage_window.window
              .Runtime_provider_usage_window.role)
      ]

(* Where an account's credential lives: a reference, never the secret. *)
let runtime_account_credential_source_typ :
    (ctx, [ `RuntimeAccountCredentialSource ]) Schema.abstract_typ =
  Schema.union "RuntimeAccountCredentialSource"

let runtime_account_credential_as_env =
  Schema.add_type runtime_account_credential_source_typ
    (Schema.obj "RuntimeAccountCredentialEnv"
       ~fields:
         [ Schema.field "name"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (name : string) -> name)
         ])

let runtime_account_credential_as_file =
  Schema.add_type runtime_account_credential_source_typ
    (Schema.obj "RuntimeAccountCredentialFile"
       ~fields:
         [ Schema.field "path"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (path : string) -> path)
         ])

let runtime_account_credential_as_official_client_home =
  Schema.add_type runtime_account_credential_source_typ
    (Schema.obj "RuntimeAccountCredentialOfficialClientHome"
       ~fields:
         [ Schema.field "client"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ ((client, _) : string * string) -> client)
         ; Schema.field "home"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ ((_, home) : string * string) -> home)
         ])

let runtime_account_credential_as_provider_row =
  Schema.add_type runtime_account_credential_source_typ
    (Schema.obj "RuntimeAccountCredentialProviderRow"
       ~fields:
         [ Schema.field "provider"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (provider : string) -> provider)
         ])

let runtime_account_credential_source_of
    (source : Runtime_quota_window.source) =
  match source with
  | Runtime_quota_window.Source_env name ->
      runtime_account_credential_as_env name
  | Runtime_quota_window.Source_file path ->
      runtime_account_credential_as_file path
  | Runtime_quota_window.Source_official_client_home { client; home } ->
      runtime_account_credential_as_official_client_home (client, home)
  | Runtime_quota_window.Source_provider_row provider ->
      runtime_account_credential_as_provider_row provider

(* What the account's provider has reported since this process started. *)
let runtime_account_usage_typ :
    (ctx, [ `RuntimeAccountUsage ]) Schema.abstract_typ =
  Schema.union "RuntimeAccountUsage"

let runtime_account_usage_as_not_reported =
  Schema.add_type runtime_account_usage_typ
    (Schema.obj "RuntimeAccountUsageNotReported"
       ~fields:
         [ Schema.field "since"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ (since : float) -> since)
         ])

let runtime_account_usage_as_reported =
  Schema.add_type runtime_account_usage_typ
    (Schema.obj "RuntimeAccountUsageReported"
       ~fields:
         [ Schema.field "windows"
             ~typ:(Schema.non_null (Schema.list (Schema.non_null usage_window_typ)))
             ~args:Arg.[]
             ~resolve:(fun _ (windows : Runtime_provider_usage_window.recorded list) ->
               windows)
         ])

let runtime_account_usage_as_reported_no_windows =
  Schema.add_type runtime_account_usage_typ
    (Schema.obj "RuntimeAccountUsageReportedNoWindows"
       ~fields:
         [ Schema.field "source"
             ~typ:(Schema.non_null usage_source_typ)
             ~args:Arg.[]
             ~resolve:(fun _ ((source, _) : Runtime_provider_usage_window.source * float) ->
               source)
         ; Schema.field "observedAt"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ ((_, observed_at) : Runtime_provider_usage_window.source * float) ->
               observed_at)
         ])

(* An account row carries the time this process began to listen, which is the
   one fact an account that has not reported has. *)
type runtime_account_row =
  { ra_since : float
  ; ra_account : Runtime_accounts_view.account
  }

let runtime_account_usage_of ~since (usage : Runtime_provider_usage_window.scope_state) =
  match usage with
  | Runtime_provider_usage_window.Not_reported_since_start ->
      runtime_account_usage_as_not_reported since
  | Runtime_provider_usage_window.Reported_no_windows { source; observed_at } ->
      runtime_account_usage_as_reported_no_windows (source, observed_at)
  | Runtime_provider_usage_window.Reported (first, rest) ->
      runtime_account_usage_as_reported (first :: rest)

(* [providerId], not [id]: Relay keys a store record by any [id] it reads,
   and a provider row name is not a global [Node] id. *)
let runtime_account_provider_typ =
  Schema.obj "RuntimeAccountProvider"
    ~fields:
      [ Schema.field "providerId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_accounts_view.provider_ref) ->
            p.Runtime_accounts_view.id)
      ; Schema.field "displayName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_accounts_view.provider_ref) ->
            p.Runtime_accounts_view.display_name)
      ]

let runtime_account_typ =
  Schema.obj "RuntimeAccount"
    ~fields:
      [ Schema.field "label"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.label)
      ; Schema.field "scopeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.scope_id)
      ; Schema.field "credentialSource"
          ~typ:(Schema.non_null runtime_account_credential_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            runtime_account_credential_source_of
              row.ra_account.Runtime_accounts_view.credential_source)
      ; Schema.field "runtimeIds"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.runtime_ids)
      ; Schema.field "credentialState"
          ~typ:(Schema.non_null runtime_credential_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.credential_state)
      ; Schema.field "providers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_account_provider_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.providers)
      ; Schema.field "usage"
          ~typ:(Schema.non_null runtime_account_usage_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            runtime_account_usage_of ~since:row.ra_since
              row.ra_account.Runtime_accounts_view.usage)
      ; Schema.field "standing" ~typ:runtime_standing_typ ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.standing)
      ]

(* ------------------------------------------------------------------------- *)
(* Query.providerAccounts                                                    *)
(* ------------------------------------------------------------------------- *)

(* What an account is: a login, or a key account with what its key file
   gave. One enum, so a login has no key state and a key account has one.
   [Provider_accounts_view.kind] carries the key state in a [Key] block that
   [load] builds fresh, and graphql compares enum values with [==], so the
   enum is given this payload-free projection of it. *)
type provider_account_kind =
  | Pak_login
  | Pak_key_readable
  | Pak_key_missing
  | Pak_key_unreadable
  | Pak_key_not_looked_at
[@@deriving enumerate]

let provider_account_kind_of = function
  | Provider_accounts_view.Login -> Pak_login
  | Provider_accounts_view.Key Provider_accounts_view.Key_readable ->
      Pak_key_readable
  | Provider_accounts_view.Key Provider_accounts_view.Key_missing ->
      Pak_key_missing
  | Provider_accounts_view.Key Provider_accounts_view.Key_unreadable ->
      Pak_key_unreadable
  | Provider_accounts_view.Key Provider_accounts_view.Key_not_looked_at ->
      Pak_key_not_looked_at

let provider_account_kind_name = function
  | Pak_login -> "LOGIN"
  | Pak_key_readable -> "KEY_READABLE"
  | Pak_key_missing -> "KEY_MISSING"
  | Pak_key_unreadable -> "KEY_UNREADABLE"
  | Pak_key_not_looked_at -> "KEY_NOT_LOOKED_AT"

let provider_account_kind_typ =
  Schema.enum "ProviderAccountKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (provider_account_kind_name v) ~value:v)
         all_of_provider_account_kind)

let provider_account_blocked_name = function
  | Provider_accounts_view.Removal_start_given_up -> "REMOVAL_START_GIVEN_UP"
  | Provider_accounts_view.Removal_key_not_removed -> "REMOVAL_KEY_NOT_REMOVED"
  | Provider_accounts_view.Removal_home_not_removed ->
      "REMOVAL_HOME_NOT_REMOVED"
  | Provider_accounts_view.Replacement_start_given_up ->
      "REPLACEMENT_START_GIVEN_UP"

let provider_account_blocked_typ =
  Schema.enum "ProviderAccountBlocked"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (provider_account_blocked_name v) ~value:v)
         Provider_accounts_view.all_blocked)

let provider_account_typ =
  Schema.obj "ProviderAccount"
    ~fields:
      [ Schema.field "providerAccountId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Provider_accounts_view.account) ->
            a.Provider_accounts_view.provider_account_id)
      ; Schema.field "integrationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Provider_accounts_view.account) ->
            a.Provider_accounts_view.integration_id)
      ; Schema.field "kind"
          ~typ:(Schema.non_null provider_account_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Provider_accounts_view.account) ->
            provider_account_kind_of a.Provider_accounts_view.kind)
      ; Schema.field "blocked" ~typ:provider_account_blocked_typ ~args:Arg.[]
          ~resolve:(fun _ (a : Provider_accounts_view.account) ->
            a.Provider_accounts_view.blocked)
      ]

let provider_unread_name = function
  | Provider_accounts_view.Unread_configuration_unavailable ->
      "CONFIGURATION_UNAVAILABLE"
  | Provider_accounts_view.Unread_template_not_declared ->
      "TEMPLATE_NOT_DECLARED"
  | Provider_accounts_view.Unread_model_not_bound -> "MODEL_NOT_BOUND"
  | Provider_accounts_view.Unread_runtime_not_bound -> "RUNTIME_NOT_BOUND"
  | Provider_accounts_view.Unread_not_materialized -> "NOT_MATERIALIZED"
  | Provider_accounts_view.Unread_key_missing -> "KEY_MISSING"
  | Provider_accounts_view.Unread_key_unreadable -> "KEY_UNREADABLE"

let provider_unread_typ =
  Schema.enum "ProviderRuntimeUnread"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (provider_unread_name v) ~value:v)
         Provider_accounts_view.all_unread)

let provider_runtime_model_typ : (ctx, [ `ProviderRuntimeModel ]) Schema.abstract_typ =
  Schema.union "ProviderRuntimeModel"

let provider_runtime_model_as_known =
  Schema.add_type provider_runtime_model_typ
    (Schema.obj "ProviderRuntimeModelKnown"
       ~fields:
         [ Schema.field "model"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (model : string) -> model)
         ])

let provider_runtime_model_as_unread =
  Schema.add_type provider_runtime_model_typ
    (Schema.obj "ProviderRuntimeModelUnread"
       ~fields:
         [ Schema.field "reason"
             ~typ:(Schema.non_null provider_unread_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (reason : Provider_accounts_view.unread) -> reason)
         ])

let provider_runtime_typ =
  Schema.obj "ProviderRuntime"
    ~fields:
      [ Schema.field "runtimeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Provider_accounts_view.runtime) ->
            r.Provider_accounts_view.runtime_id)
      ; Schema.field "providerAccountId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Provider_accounts_view.runtime) ->
            r.Provider_accounts_view.provider_account_id)
      ; Schema.field "model"
          ~typ:(Schema.non_null provider_runtime_model_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Provider_accounts_view.runtime) ->
            match r.Provider_accounts_view.model with
            | Provider_accounts_view.Model model ->
                provider_runtime_model_as_known model
            | Provider_accounts_view.Unread reason ->
                provider_runtime_model_as_unread reason)
      ]

let provider_accounts_typ =
  Schema.obj "ProviderAccounts"
    ~fields:
      [ Schema.field "accounts"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null provider_account_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Provider_accounts_view.t) ->
            v.Provider_accounts_view.accounts)
      ; Schema.field "runtimes"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null provider_runtime_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Provider_accounts_view.t) ->
            v.Provider_accounts_view.runtimes)
      ]

(* ------------------------------------------------------------------------- *)
(* Runtime params                                                            *)
(* ------------------------------------------------------------------------- *)

(* A registered param writes its value as JSON, and the registry hands it
   over as [Yojson.Safe.t]. The answer names each shape that JSON can have:
   a whole number, a fraction, a boolean or a string. A JSON null is GraphQL
   null. A list or an object (no param registers one) goes as its JSON text,
   so the answer never drops a value. The members name their one field
   differently ([intValue], [floatValue]): GraphQL asks the fields of a
   selection to agree in type when they share a name, and [Int] and [Float]
   do not. *)
let runtime_param_value_typ : (ctx, [ `RuntimeParamValue ]) Schema.abstract_typ =
  Schema.union "RuntimeParamValue"

let runtime_param_int_value_typ =
  Schema.obj "RuntimeParamIntValue"
    ~fields:
      [ Schema.field "intValue"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (value : int) -> value)
      ]

let runtime_param_float_value_typ =
  Schema.obj "RuntimeParamFloatValue"
    ~fields:
      [ Schema.field "floatValue"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (value : float) -> value)
      ]

let runtime_param_bool_value_typ =
  Schema.obj "RuntimeParamBoolValue"
    ~fields:
      [ Schema.field "boolValue"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (value : bool) -> value)
      ]

let runtime_param_text_value_typ =
  Schema.obj "RuntimeParamTextValue"
    ~fields:
      [ Schema.field "textValue"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (value : string) -> value)
      ]

let runtime_param_structured_value_typ =
  Schema.obj "RuntimeParamStructuredValue"
    ~fields:
      [ Schema.field "json"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (json : string) -> json)
      ]

let runtime_param_as_int =
  Schema.add_type runtime_param_value_typ runtime_param_int_value_typ

let runtime_param_as_float =
  Schema.add_type runtime_param_value_typ runtime_param_float_value_typ

let runtime_param_as_bool =
  Schema.add_type runtime_param_value_typ runtime_param_bool_value_typ

let runtime_param_as_text =
  Schema.add_type runtime_param_value_typ runtime_param_text_value_typ

let runtime_param_as_structured =
  Schema.add_type runtime_param_value_typ runtime_param_structured_value_typ

let wrap_runtime_param_value (value : Yojson.Safe.t) =
  match value with
  | `Null -> None
  | `Int n -> Some (runtime_param_as_int n)
  | `Float f -> Some (runtime_param_as_float f)
  | `Bool b -> Some (runtime_param_as_bool b)
  | `String s -> Some (runtime_param_as_text s)
  | (`Intlit _ | `Assoc _ | `List _) as structured ->
      Some (runtime_param_as_structured (Yojson.Safe.to_string structured))

let runtime_param_meta_typ =
  Schema.obj "RuntimeParamMeta"
    ~fields:
      [ Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) -> m.description)
      ; Schema.field "valueType"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) -> m.value_type)
      ; Schema.field "minValue"
          ~typ:runtime_param_value_typ
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) ->
            Option.bind m.min_value wrap_runtime_param_value)
      ; Schema.field "maxValue"
          ~typ:runtime_param_value_typ
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) ->
            Option.bind m.max_value wrap_runtime_param_value)
      ; Schema.field "choices"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) -> m.choices)
      ]

(* One row of [Runtime_params.registry]: key, current value, default value,
   whether an override is set, and the optional display metadata. *)
type runtime_param_row =
  string * Yojson.Safe.t * Yojson.Safe.t * bool * Runtime_params.param_meta option

let runtime_param_typ =
  Schema.obj "RuntimeParam"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((key, _, _, _, _) : runtime_param_row) -> key)
      ; Schema.field "current"
          ~typ:runtime_param_value_typ
          ~args:Arg.[]
          ~resolve:(fun _ ((_, current, _, _, _) : runtime_param_row) ->
            wrap_runtime_param_value current)
      ; Schema.field "default"
          ~typ:runtime_param_value_typ
          ~args:Arg.[]
          ~resolve:(fun _ ((_, _, default, _, _) : runtime_param_row) ->
            wrap_runtime_param_value default)
      ; Schema.field "hasOverride"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, _, _, has_override, _) : runtime_param_row) ->
            has_override)
      ; Schema.field "meta"
          ~typ:runtime_param_meta_typ
          ~args:Arg.[]
          ~resolve:(fun _ ((_, _, _, _, meta) : runtime_param_row) -> meta)
      ]

(* ------------------------------------------------------------------------- *)
(* Task loop                                                                 *)
(* ------------------------------------------------------------------------- *)

type task_loop_snapshot_view = {
  tl_window_days : int;
  tl_generated_at : string;
  tl_loop : Dashboard_task_loop.t;
  tl_unreadable_rows : int;
}

type task_loop_unreadable_view = {
  tlu_window_days : int;
  tlu_generated_at : string;
  tlu_error : string;
}

let task_loop_window_arg_typ =
  Arg.enum "TaskLoopWindow"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (task_loop_window_name v) ~value:v)
         all_of_task_loop_window)

let task_loop_durations_typ =
  Schema.obj "TaskLoopDurations"
    ~fields:
      [ Schema.field "samples"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Dashboard_task_loop.durations) -> d.samples)
      ; Schema.field "p50Seconds"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Dashboard_task_loop.durations) -> d.p50_s)
      ; Schema.field "p90Seconds"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Dashboard_task_loop.durations) -> d.p90_s)
      ]

let task_loop_after_rejection_typ =
  Schema.obj "TaskLoopAfterRejection"
    ~fields:
      [ Schema.field "resubmitted"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.resubmitted)
      ; Schema.field "released"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.released)
      ; Schema.field "cancelled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.cancelled)
      ; Schema.field "completed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.completed)
      ; Schema.field "unanswered"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.unanswered)
      ]

let task_loop_snapshot_typ =
  Schema.obj "TaskLoopSnapshot"
    ~fields:
      [ Schema.field "windowDays"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_window_days)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_generated_at)
      ; Schema.field "windowStart"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            Masc_domain.iso8601_of_unix_seconds s.tl_loop.window_start)
      ; Schema.field "windowEnd"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            Masc_domain.iso8601_of_unix_seconds s.tl_loop.window_end)
      ; Schema.field "approved"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_loop.approved)
      ; Schema.field "rejected"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_loop.rejected)
      ; Schema.field "submitToVerdict"
          ~typ:task_loop_durations_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.submit_to_verdict)
      ; Schema.field "verdictsWithoutSubmission"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.verdicts_without_submission)
      ; Schema.field "rejectionToNextMove"
          ~typ:task_loop_durations_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.rejection_to_next_move)
      ; Schema.field "rejectionToResubmission"
          ~typ:task_loop_durations_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.rejection_to_resubmission)
      ; Schema.field "afterRejection"
          ~typ:(Schema.non_null task_loop_after_rejection_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.after_rejection)
      ; Schema.field "unreadableRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_unreadable_rows)
      ]

let task_loop_unreadable_typ =
  Schema.obj "TaskLoopUnreadable"
    ~fields:
      [ Schema.field "windowDays"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : task_loop_unreadable_view) -> u.tlu_window_days)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : task_loop_unreadable_view) -> u.tlu_generated_at)
      ; Schema.field "error"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : task_loop_unreadable_view) -> u.tlu_error)
      ]

let task_loop_result_typ : (ctx, [ `TaskLoopResult ]) Schema.abstract_typ =
  Schema.union "TaskLoopResult"

let task_loop_as_snapshot =
  Schema.add_type task_loop_result_typ task_loop_snapshot_typ

let task_loop_as_unreadable =
  Schema.add_type task_loop_result_typ task_loop_unreadable_typ

let load_task_loop_result (config : Workspace_utils.config)
    (window : task_loop_window) =
  let now = Unix.gettimeofday () in
  let days = days_of_task_loop_window window in
  let generated_at = Masc_domain.iso8601_of_unix_seconds now in
  let window_start = now -. (Float.of_int days *. Masc_time_constants.day) in
  match Dashboard_task_loop.read config ~window_start ~window_end:now with
  | Ok { loop; unreadable_rows } ->
      task_loop_as_snapshot
        {
          tl_window_days = days;
          tl_generated_at = generated_at;
          tl_loop = loop;
          tl_unreadable_rows = unreadable_rows;
        }
  | Error error ->
      task_loop_as_unreadable
        {
          tlu_window_days = days;
          tlu_generated_at = generated_at;
          tlu_error = Dated_jsonl.read_error_to_string error;
        }

(* ------------------------------------------------------------------------- *)
(* Harness health                                                            *)
(* ------------------------------------------------------------------------- *)

let harness_max_recent_verdicts = 8
let harness_max_signal_scan = 500
let harness_calibration_scan_rows = 5000
let harness_max_failure_reasons = 5
let harness_evaluator_stale_after_s = 12. *. Masc_time_constants.hour
let harness_evaluator_fallback_warning_ratio = 0.8

let harness_scope_note =
  "The safety harness tracks supporting evaluator and long-running continuity \
   rails, so these signals are not a direct keep/discard judge for generator \
   iterations."

type harness_model_identity_unobserved_causes = {
  hmi_producer : int;
  hmi_evaluator : int;
  hmi_both : int;
}

type harness_model_identity_observation = {
  hmio_observed_verdict_count : int;
  hmio_unobserved_verdict_count : int;
  hmio_same_model_identity_count : int;
  hmio_distinct_model_identity_count : int;
  hmio_distinct_model_identity_rate : float option;
  hmio_unobserved_causes : harness_model_identity_unobserved_causes;
}

type harness_gate_count = {
  hgc_gate : harness_evaluation_gate;
  hgc_count : int;
}

type harness_calibration_stats = {
  hcs_total_verdicts : int;
  hcs_approve_count : int;
  hcs_reject_count : int;
  hcs_gate_distribution : harness_gate_count list;
  hcs_labeled_count : int;
  hcs_false_positive_count : int;
  hcs_false_negative_count : int;
  hcs_agreement_rate : float option;
  hcs_fallback_count : int;
  hcs_verdicts_with_generator_runtime : int;
  hcs_distinct_runtime_count : int;
  hcs_distinct_runtime_rate : float option;
  hcs_model_identity_observation : harness_model_identity_observation;
  hcs_recent_fallback_reasons : string list;
  hcs_unreadable_record_count : int;
}

type harness_health_overview = {
  hho_evaluator_status : harness_rail_status;
  hho_last_signal_at : float option;
  hho_stale_at : float option;
  hho_fallback_ratio : float option;
}

type harness_verdict_row = {
  hvr_timestamp : float;
  hvr_task_id : string;
  hvr_task_title : string;
  hvr_agent_name : string;
  hvr_gate : harness_evaluation_gate;
  hvr_decision : harness_verdict_decision;
  hvr_reason : string;
  hvr_evaluator_runtime : string;
  hvr_fallback_reason : string option;
  hvr_notes_hash : string;
}

type harness_health_snapshot = {
  hhs_generated_at : float;
  hhs_scope_note : string;
  hhs_overview : harness_health_overview;
  hhs_calibration : harness_calibration_stats;
  hhs_recent_verdicts : harness_verdict_row list;
  hhs_recent_verdicts_unreadable_count : int;
}

module Harness_health_cache_key = struct
  type t = {
    base_path : string;
    since : string option;
    until : string option;
  }

  let compare (a : t) (b : t) =
    match String.compare a.base_path b.base_path with
    | 0 -> (
        match Option.compare String.compare a.since b.since with
        | 0 -> Option.compare String.compare a.until b.until
        | c -> c)
    | c -> c
end

module HarnessHealthCacheMap = Map.Make (Harness_health_cache_key)

type cached_harness_health_entry = {
  hh_cached_at : float;
  hh_entry_id : int;
  hh_snapshot : harness_health_snapshot;
}

type harness_health_cache_state = {
  hhc_gen : int;
  hhc_entries : cached_harness_health_entry HarnessHealthCacheMap.t;
}

let harness_health_cache : harness_health_cache_state Atomic.t =
  Atomic.make { hhc_gen = 0; hhc_entries = HarnessHealthCacheMap.empty }

let rec atomic_update_harness_health_cache_committed f =
  let cur = Atomic.get harness_health_cache in
  match f cur with
  | None -> false
  | Some next ->
      if Atomic.compare_and_set harness_health_cache cur next then true
      else atomic_update_harness_health_cache_committed f

let is_harness_health_entry_live ~now (entry : cached_harness_health_entry) =
  now >= entry.hh_cached_at
  && now -. entry.hh_cached_at <= harness_health_cache_ttl_s

let insert_bounded_harness_health_cache ~now
    (key : Harness_health_cache_key.t)
    (entry : cached_harness_health_entry) entries =
  (* Sweep only expired entries; preserve entries with [hh_cached_at > now]
     so a slower concurrent loader does not drop a newer entry. *)
  let live_entries =
    HarnessHealthCacheMap.filter
      (fun _ e -> now -. e.hh_cached_at <= harness_health_cache_ttl_s)
      entries
  in
  let with_entry = HarnessHealthCacheMap.add key entry live_entries in
  let rec trim_to_max map =
    if HarnessHealthCacheMap.cardinal map <= harness_health_cache_max_entries
    then map
    else
      let victim =
        HarnessHealthCacheMap.fold
          (fun k e best ->
            if Harness_health_cache_key.compare k key = 0 then best
            else
              match best with
              | None -> Some (k, e)
              | Some (best_k, best_e) ->
                  let cmp_ts =
                    Float.compare e.hh_cached_at best_e.hh_cached_at
                  in
                  if
                    cmp_ts < 0
                    || (cmp_ts = 0
                        && Harness_health_cache_key.compare k best_k < 0)
                  then Some (k, e)
                  else best)
          map None
      in
      match victim with
      | None -> map
      | Some (victim_k, _) ->
          trim_to_max (HarnessHealthCacheMap.remove victim_k map)
  in
  trim_to_max with_entry

let invalidate_harness_health_cache ?base_path () =
  ignore
    (atomic_update_harness_health_cache_committed (fun cur ->
         let hhc_entries =
           match base_path with
           | None -> HarnessHealthCacheMap.empty
           | Some path ->
               HarnessHealthCacheMap.filter
                 (fun (k : Harness_health_cache_key.t) _ ->
                   not (String.equal k.base_path path))
                 cur.hhc_entries
         in
         Some { hhc_gen = cur.hhc_gen + 1; hhc_entries }))

type 'a cached_workspace_memory_entry = {
  wm_cached_at : float;
  wm_entry_id : int;
  wm_value : 'a;
}

type 'a workspace_memory_cache_state = {
  wmc_gen : int;
  wmc_entries : 'a cached_workspace_memory_entry StringMap.t;
}

let workspace_memory_ledger_cache :
    Workspace_memory_ledger_view.view workspace_memory_cache_state Atomic.t =
  Atomic.make { wmc_gen = 0; wmc_entries = StringMap.empty }

let workspace_memory_context_cache :
    Workspace_memory_context.view workspace_memory_cache_state Atomic.t =
  Atomic.make { wmc_gen = 0; wmc_entries = StringMap.empty }

let rec atomic_update_workspace_memory_cache_committed cache f =
  let cur = Atomic.get cache in
  match f cur with
  | None -> false
  | Some next ->
      if Atomic.compare_and_set cache cur next then true
      else atomic_update_workspace_memory_cache_committed cache f

let is_workspace_memory_entry_live ~now entry =
  now >= entry.wm_cached_at
  && now -. entry.wm_cached_at <= workspace_memory_cache_ttl_s

let insert_bounded_workspace_memory_cache ~now key entry entries =
  let live_entries =
    StringMap.filter
      (fun _ e -> now -. e.wm_cached_at <= workspace_memory_cache_ttl_s)
      entries
  in
  let with_entry =
    match StringMap.find_opt key live_entries with
    | Some existing when existing.wm_cached_at > entry.wm_cached_at ->
        live_entries
    | Some _ | None -> StringMap.add key entry live_entries
  in
  let rec trim_to_max map =
    if StringMap.cardinal map <= workspace_memory_cache_max_entries then map
    else
      let victim =
        StringMap.fold
          (fun k e best ->
            if String.equal k key then best
            else
              match best with
              | None -> Some (k, e)
              | Some (best_k, best_e) ->
                  let cmp_ts = Float.compare e.wm_cached_at best_e.wm_cached_at in
                  if cmp_ts < 0 || (cmp_ts = 0 && String.compare k best_k < 0) then
                    Some (k, e)
                  else best)
          map None
      in
      match victim with
      | None -> map
      | Some (victim_k, _) -> trim_to_max (StringMap.remove victim_k map)
  in
  trim_to_max with_entry

let invalidate_workspace_memory_cache_cell cache ?base_path () =
  ignore
    (atomic_update_workspace_memory_cache_committed cache (fun cur ->
         let wmc_entries =
           match base_path with
           | None -> StringMap.empty
           | Some path -> StringMap.remove path cur.wmc_entries
         in
         Some { wmc_gen = cur.wmc_gen + 1; wmc_entries }))

let invalidate_workspace_memory_cache ?base_path () =
  invalidate_workspace_memory_cache_cell workspace_memory_ledger_cache
    ?base_path ();
  invalidate_workspace_memory_cache_cell workspace_memory_context_cache
    ?base_path ()

let is_valid_yyyy_mm_dd (s : string) : bool =
  Option.is_some (Dated_jsonl.Layout.parse_date s)

let normalize_optional_date ~field = function
  | None | Some "" -> Ok None
  | Some s ->
      if is_valid_yyyy_mm_dd s then Ok (Some s)
      else
        Error
          (Printf.sprintf
             "Invalid harnessHealth %s date %S: expected valid YYYY-MM-DD"
             field s)

let validate_harness_health_window ~since ~until =
  match normalize_optional_date ~field:"since" since with
  | Error msg -> Error msg
  | Ok since -> (
      match normalize_optional_date ~field:"until" until with
      | Error msg -> Error msg
      | Ok until -> (
          match (since, until) with
          | Some s, Some u when String.compare s u > 0 ->
              Error
                (Printf.sprintf
                   "Invalid harnessHealth date range: since (%s) must not be \
                    after until (%s)"
                   s u)
          | None, None | None, Some _ | Some _, None | Some _, Some _ ->
              Ok (since, until)))

(* [Eval_calibration.read_window] defaults missing [since] to ["2020-01-01"]
   and missing [until] to ["2099-12-31"]. Expand the omitted side whenever a
   validated one-sided bound falls outside that default span so the window
   never silently inverts. *)
let effective_harness_health_window ~since ~until =
  match (since, until) with
  | None, Some u when String.compare u "2020-01-01" < 0 ->
      (Some "0000-01-01", Some u)
  | Some s, None when String.compare s "2099-12-31" > 0 ->
      (Some s, Some "9999-12-31")
  | None, None | None, Some _ | Some _, None | Some _, Some _ -> (since, until)

let identity_matching predicate identity =
  Option.bind identity (fun id -> if predicate id then Some id else None)

let newest_by_hash hash_of records =
  List.fold_left
    (fun newest record -> StringMap.add (hash_of record) record newest)
    StringMap.empty records

let load_harness_calibration_stats ?since ?until ~base_path () :
    harness_calibration_stats =
  let window =
    Eval_calibration.read_window ?since ?until ~base_path
      ~max_rows:harness_calibration_scan_rows ()
  in
  let ( approve_count,
        reject_count,
        structured_count,
        invalid_count,
        unavailable_count,
        fallback_count,
        recent_fallback_reasons,
        verdicts_with_generator,
        distinct_runtime_count ) =
    List.fold_left
      (fun (ac, rc, sc, ic, uc, fc, fbr, vwg, drc)
           (record : Eval_calibration.verdict_record) ->
        let ac', rc' =
          match record.verdict with
          | Task.Anti_rationalization.Approve _ -> (ac + 1, rc)
          | Task.Anti_rationalization.Reject _ -> (ac, rc + 1)
        in
        let sc', ic', uc', evaluator_failed =
          match record.gate with
          | Task.Anti_rationalization.Structured_tool ->
              (sc + 1, ic, uc, false)
          | Task.Anti_rationalization.Invalid_verdict ->
              (sc, ic + 1, uc, true)
          | Task.Anti_rationalization.Evaluator_unavailable ->
              (sc, ic, uc + 1, true)
        in
        let vwg', drc' =
          match record.generator_runtime with
          | Some gen_runtime
            when (not (String.equal gen_runtime ""))
                 && not (String.equal record.evaluator_runtime "") ->
              ( vwg + 1,
                if not (String.equal gen_runtime record.evaluator_runtime) then
                  drc + 1
                else drc )
          | Some _ | None -> (vwg, drc)
        in
        let fc' = if evaluator_failed then fc + 1 else fc in
        let fbr' =
          if evaluator_failed && List.length fbr < harness_max_failure_reasons
          then
            match record.fallback_reason with
            | Some reason when not (String.equal reason "") -> reason :: fbr
            | Some _ | None -> fbr
          else fbr
        in
        (ac', rc', sc', ic', uc', fc', fbr', vwg', drc'))
      (0, 0, 0, 0, 0, 0, [], 0, 0)
      window.verdicts
  in
  let total_verdicts = List.length window.verdicts in
  (* Matches StringMap.bindings order on Task.Anti_rationalization.gate_to_string:
     evaluator_unavailable < invalid_verdict < structured_tool. *)
  let gate_distribution =
    [ (Heg_evaluator_unavailable, unavailable_count)
    ; (Heg_invalid_verdict, invalid_count)
    ; (Heg_structured_tool, structured_count)
    ]
    |> List.filter_map (fun (gate, count) ->
           if count > 0 then Some { hgc_gate = gate; hgc_count = count }
           else None)
  in
  let verdict_hashes =
    newest_by_hash
      (fun (record : Eval_calibration.verdict_record) -> record.notes_hash)
      window.verdicts
  in
  let labeled_hashes =
    newest_by_hash
      (fun (record : Eval_calibration.label_record) -> record.notes_hash)
      window.labels
  in
  let false_pos, false_neg, agree =
    StringMap.fold
      (fun hash (verdict : Eval_calibration.verdict_record) (fp, fn, ag) ->
        match StringMap.find_opt hash labeled_hashes with
        | None -> (fp, fn, ag)
        | Some (label : Eval_calibration.label_record) -> (
            match (verdict.verdict, label.human_verdict) with
            | Task.Anti_rationalization.Approve _, Eval_calibration.Reject_label
              ->
                (fp + 1, fn, ag)
            | Task.Anti_rationalization.Reject _, Eval_calibration.Approve_label
              ->
                (fp, fn + 1, ag)
            | Task.Anti_rationalization.Approve _, Eval_calibration.Approve_label
            | Task.Anti_rationalization.Reject _, Eval_calibration.Reject_label
              ->
                (fp, fn, ag + 1)))
      verdict_hashes (0, 0, 0)
  in
  let labeled_total = false_pos + false_neg + agree in
  let agreement_rate =
    if labeled_total = 0 then None
    else Some (float_of_int agree /. float_of_int labeled_total)
  in
  let distinct_runtime_rate =
    if verdicts_with_generator = 0 then None
    else
      Some
        (float_of_int distinct_runtime_count
        /. float_of_int verdicts_with_generator)
  in
  let pair_summary =
    List.map
      (fun (record : Eval_calibration.verdict_record) ->
        let producer_identity =
          identity_matching
            (fun (identity : Runtime_response_identity.t) ->
              String.equal identity.actor record.agent_name)
            record.producer_execution
        in
        let evaluator_identity =
          identity_matching
            (fun (identity : Runtime_response_identity.t) ->
              String.equal identity.runtime_id record.evaluator_runtime)
            record.evaluator_execution
        in
        (producer_identity, evaluator_identity))
      window.verdicts
    |> Runtime_response_identity.summarize_pairs
  in
  let observed =
    pair_summary.same_model_identity_count
    + pair_summary.distinct_model_identity_count
  in
  let unobserved =
    pair_summary.producer_unobserved_count
    + pair_summary.evaluator_unobserved_count
    + pair_summary.both_unobserved_count
  in
  let model_identity_observation =
    {
      hmio_observed_verdict_count = observed;
      hmio_unobserved_verdict_count = unobserved;
      hmio_same_model_identity_count = pair_summary.same_model_identity_count;
      hmio_distinct_model_identity_count =
        pair_summary.distinct_model_identity_count;
      hmio_distinct_model_identity_rate =
        (if observed = 0 then None
         else
           Some
             (float_of_int pair_summary.distinct_model_identity_count
             /. float_of_int observed));
      hmio_unobserved_causes =
        {
          hmi_producer = pair_summary.producer_unobserved_count;
          hmi_evaluator = pair_summary.evaluator_unobserved_count;
          hmi_both = pair_summary.both_unobserved_count;
        };
    }
  in
  {
    hcs_total_verdicts = total_verdicts;
    hcs_approve_count = approve_count;
    hcs_reject_count = reject_count;
    hcs_gate_distribution = gate_distribution;
    hcs_labeled_count = labeled_total;
    hcs_false_positive_count = false_pos;
    hcs_false_negative_count = false_neg;
    hcs_agreement_rate = agreement_rate;
    hcs_fallback_count = fallback_count;
    hcs_verdicts_with_generator_runtime = verdicts_with_generator;
    hcs_distinct_runtime_count = distinct_runtime_count;
    hcs_distinct_runtime_rate = distinct_runtime_rate;
    hcs_model_identity_observation = model_identity_observation;
    hcs_recent_fallback_reasons = List.rev recent_fallback_reasons;
    hcs_unreadable_record_count = window.unreadable_rows;
  }

let compare_harness_verdict_key
    (ts1, task1, notes1, agent1, runtime1)
    (ts2, task2, notes2, agent2, runtime2) =
  match Float.compare ts2 ts1 with
  | 0 ->
      (match String.compare task1 task2 with
       | 0 ->
           (match String.compare notes1 notes2 with
            | 0 ->
                (match String.compare agent1 agent2 with
                 | 0 -> String.compare runtime1 runtime2
                 | order -> order)
            | order -> order)
       | order -> order)
  | order -> order

let load_harness_health_snapshot ?since ?until ~base_path () :
    harness_health_snapshot =
  let since, until = effective_harness_health_window ~since ~until in
  let calibration =
    load_harness_calibration_stats ?since ?until ~base_path ()
  in
  let recent_window =
    Eval_calibration.read_window ?since ?until ~base_path
      ~max_rows:harness_max_signal_scan ()
  in
  let sorted_recent =
    List.sort
      (fun (left : Eval_calibration.verdict_record)
           (right : Eval_calibration.verdict_record) ->
        compare_harness_verdict_key
          ( left.timestamp,
            left.task_id,
            left.notes_hash,
            left.agent_name,
            left.evaluator_runtime )
          ( right.timestamp,
            right.task_id,
            right.notes_hash,
            right.agent_name,
            right.evaluator_runtime ))
      recent_window.verdicts
  in
  let trimmed_recent =
    if List.length sorted_recent <= harness_max_recent_verdicts then
      sorted_recent
    else
      List.filteri
        (fun idx _ -> idx < harness_max_recent_verdicts)
        sorted_recent
  in
  let now = Time_compat.now () in
  let verdict_last =
    match trimmed_recent with
    | (item : Eval_calibration.verdict_record) :: _ -> Some item.timestamp
    | [] -> None
  in
  let fallback_ratio =
    if calibration.hcs_total_verdicts = 0 then 0.0
    else
      float_of_int calibration.hcs_fallback_count
      /. float_of_int calibration.hcs_total_verdicts
  in
  let evaluator_status =
    if calibration.hcs_total_verdicts = 0 then Hrs_idle
    else
      match verdict_last with
      | Some ts when now -. ts > harness_evaluator_stale_after_s -> Hrs_stale
      | Some _ | None ->
          if fallback_ratio > harness_evaluator_fallback_warning_ratio then
            Hrs_warning
          else Hrs_healthy
  in
  let overview =
    {
      hho_evaluator_status = evaluator_status;
      hho_last_signal_at = verdict_last;
      hho_stale_at =
        Option.map
          (fun ts -> ts +. harness_evaluator_stale_after_s)
          verdict_last;
      hho_fallback_ratio =
        (if calibration.hcs_total_verdicts = 0 then None else Some fallback_ratio);
    }
  in
  let recent_verdicts =
    List.map
      (fun (item : Eval_calibration.verdict_record) ->
        let hvr_decision, hvr_reason =
          harness_verdict_decision_and_reason item.verdict
        in
        {
          hvr_timestamp = item.timestamp;
          hvr_task_id = item.task_id;
          hvr_task_title = item.task_title;
          hvr_agent_name = item.agent_name;
          hvr_gate = harness_evaluation_gate_of item.gate;
          hvr_decision;
          hvr_reason;
          hvr_evaluator_runtime = item.evaluator_runtime;
          hvr_fallback_reason = item.fallback_reason;
          hvr_notes_hash = item.notes_hash;
        })
      trimmed_recent
  in
  {
    hhs_generated_at = now;
    hhs_scope_note = harness_scope_note;
    hhs_overview = overview;
    hhs_calibration = calibration;
    hhs_recent_verdicts = recent_verdicts;
    hhs_recent_verdicts_unreadable_count = recent_window.unreadable_rows;
  }

(* The shared World Memory ledger the Curator writes. A missing ledger is a
   status, not an error; a corrupt one fails the read. Claims and conflicts are
   both an id with a text, so they share one row type. *)
type workspace_memory_ledger_status_word =
  | Ledger_status_missing
  | Ledger_status_available

let workspace_memory_ledger_status_word = function
  | Workspace_memory_ledger_view.Ledger_missing -> Ledger_status_missing
  | Workspace_memory_ledger_view.Ledger_available _ -> Ledger_status_available

let workspace_memory_ledger_status_typ =
  Schema.enum "WorkspaceMemoryLedgerStatus"
    ~values:
      [ Schema.enum_value "MISSING" ~value:Ledger_status_missing
      ; Schema.enum_value "AVAILABLE" ~value:Ledger_status_available
      ]

let workspace_memory_ledger_source_state_typ =
  Schema.enum "WorkspaceMemoryLedgerSourceState"
    ~values:
      [ Schema.enum_value "PRESENT"
          ~value:Workspace_memory_ledger_view.Source_present
      ; Schema.enum_value "ABSENT"
          ~value:Workspace_memory_ledger_view.Source_absent
      ; Schema.enum_value "UNAVAILABLE"
          ~value:Workspace_memory_ledger_view.Source_unavailable
      ]

type workspace_memory_ledger_disposition_word =
  | Ledger_disposition_claim
  | Ledger_disposition_conflict
  | Ledger_disposition_excluded

let workspace_memory_ledger_disposition_word = function
  | Workspace_memory_ledger.Claim_member _ -> Ledger_disposition_claim
  | Workspace_memory_ledger.Conflict_member _ -> Ledger_disposition_conflict
  | Workspace_memory_ledger.Excluded _ -> Ledger_disposition_excluded

let workspace_memory_ledger_disposition_kind_typ =
  Schema.enum "WorkspaceMemoryLedgerDispositionKind"
    ~values:
      [ Schema.enum_value "CLAIM" ~value:Ledger_disposition_claim
      ; Schema.enum_value "CONFLICT" ~value:Ledger_disposition_conflict
      ; Schema.enum_value "EXCLUDED" ~value:Ledger_disposition_excluded
      ]

let workspace_memory_ledger_entry_typ =
  Schema.obj "WorkspaceMemoryLedgerEntry"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~doc:"The claim id or the conflict id."
          ~resolve:(fun _ ((id, _) : string * string) -> id)
      ; Schema.field "text"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~doc:"The claim, or the conflict description."
          ~resolve:(fun _ ((_, text) : string * string) -> text)
      ]

let workspace_memory_ledger_disposition_typ =
  Schema.obj "WorkspaceMemoryLedgerDisposition"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null workspace_memory_ledger_disposition_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Workspace_memory_ledger.disposition) ->
            workspace_memory_ledger_disposition_word d)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~doc:
            "The claim id, the conflict id, or the Curator's reason for \
             leaving the fact out, by kind."
          ~resolve:(fun _ (d : Workspace_memory_ledger.disposition) ->
            match d with
            | Workspace_memory_ledger.Claim_member id -> id
            | Workspace_memory_ledger.Conflict_member id -> id
            | Workspace_memory_ledger.Excluded reason -> reason)
      ]

let workspace_memory_ledger_fact_typ =
  Schema.obj "WorkspaceMemoryLedgerFact"
    ~fields:
      [ Schema.field "disposition"
          ~typ:(Schema.non_null workspace_memory_ledger_disposition_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Workspace_memory_ledger_view.fact_row) ->
            f.disposition)
      ; Schema.field "currentClaim"
          ~typ:Schema.string
          ~args:Arg.[]
          ~doc:"The claim the fact's Keeper store holds now, when it holds one."
          ~resolve:(fun _ (f : Workspace_memory_ledger_view.fact_row) ->
            f.current_claim)
      ; Schema.field "sourceState"
          ~typ:(Schema.non_null workspace_memory_ledger_source_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Workspace_memory_ledger_view.fact_row) ->
            f.source_state)
      ]

let workspace_memory_ledger_typ =
  Schema.obj "WorkspaceMemoryLedger"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null workspace_memory_ledger_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            workspace_memory_ledger_status_word v)
      ; Schema.field "ledgerSha256"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            match v with
            | Workspace_memory_ledger_view.Ledger_missing -> None
            | Workspace_memory_ledger_view.Ledger_available { ledger_sha256; _ }
              -> Some ledger_sha256)
      ; Schema.field "claims"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_ledger_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            match v with
            | Workspace_memory_ledger_view.Ledger_missing -> []
            | Workspace_memory_ledger_view.Ledger_available { ledger; _ } ->
                Workspace_memory_ledger.claims ledger)
      ; Schema.field "conflicts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_ledger_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            match v with
            | Workspace_memory_ledger_view.Ledger_missing -> []
            | Workspace_memory_ledger_view.Ledger_available { ledger; _ } ->
                Workspace_memory_ledger.conflicts ledger)
      ; Schema.field "facts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_ledger_fact_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            match v with
            | Workspace_memory_ledger_view.Ledger_missing -> []
            | Workspace_memory_ledger_view.Ledger_available { facts; _ } -> facts)
      ]

let harness_rail_status_typ =
  Schema.enum "HarnessRailStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (harness_rail_status_name v) ~value:v)
         all_of_harness_rail_status)

(* What each Keeper's two memory stores hold now, read store by store. A store
   with no file is its own answer, a store that could not be read carries why,
   and one that was read carries its revision and how many facts it holds. The
   Keeper inventory can fail as a whole, which leaves no Keeper rows. *)
type workspace_memory_context_store =
  | Context_store_missing
  | Context_store_unavailable of string
  | Context_store_available of { revision : int; fact_count : int }

let workspace_memory_context_store_missing_typ =
  Schema.obj "WorkspaceMemoryContextStoreMissing"
    ~fields:
      [ Schema.field "missing"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~doc:"Always true: the store has no file, which reads as empty state."
          ~resolve:(fun _ () -> true)
      ]

let workspace_memory_context_store_unavailable_typ =
  Schema.obj "WorkspaceMemoryContextStoreUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ detail -> detail)
      ]

let workspace_memory_context_store_available_typ =
  Schema.obj "WorkspaceMemoryContextStoreAvailable"
    ~fields:
      [ Schema.field "revision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((revision, _) : int * int) -> revision)
      ; Schema.field "factCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, fact_count) : int * int) -> fact_count)
      ]

let workspace_memory_context_store_typ :
    (ctx, [ `WorkspaceMemoryContextStore ]) Schema.abstract_typ =
  Schema.union "WorkspaceMemoryContextStore"

let context_store_as_missing =
  Schema.add_type workspace_memory_context_store_typ
    workspace_memory_context_store_missing_typ

let context_store_as_unavailable =
  Schema.add_type workspace_memory_context_store_typ
    workspace_memory_context_store_unavailable_typ

let context_store_as_available =
  Schema.add_type workspace_memory_context_store_typ
    workspace_memory_context_store_available_typ

let wrap_workspace_memory_context_store = function
  | Context_store_missing -> context_store_as_missing ()
  | Context_store_unavailable detail -> context_store_as_unavailable detail
  | Context_store_available { revision; fact_count } ->
      context_store_as_available (revision, fact_count)

let workspace_memory_context_store_of_observation ~revision ~fact_count =
  function
  | Workspace_memory_context.Missing -> Context_store_missing
  | Workspace_memory_context.Unavailable detail ->
      Context_store_unavailable detail
  | Workspace_memory_context.Available snapshot ->
      Context_store_available
        { revision = revision snapshot; fact_count = fact_count snapshot }

let workspace_memory_context_keeper_typ =
  Schema.obj "WorkspaceMemoryContextKeeper"
    ~fields:
      [ Schema.field "keeperId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Workspace_memory_context.keeper) -> k.keeper_id)
      ; Schema.field "ordinary"
          ~typ:(Schema.non_null workspace_memory_context_store_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Workspace_memory_context.keeper) ->
            wrap_workspace_memory_context_store
              (workspace_memory_context_store_of_observation
                 ~revision:(fun (s : Keeper_memory_os_current.t) -> s.revision)
                 ~fact_count:(fun (s : Keeper_memory_os_current.t) ->
                   List.length s.facts)
                 k.ordinary))
      ; Schema.field "sourceBound"
          ~typ:(Schema.non_null workspace_memory_context_store_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Workspace_memory_context.keeper) ->
            wrap_workspace_memory_context_store
              (workspace_memory_context_store_of_observation
                 ~revision:(fun (s : Keeper_memory_source_current.t) ->
                   s.revision)
                 ~fact_count:(fun (s : Keeper_memory_source_current.t) ->
                   List.length s.facts)
                 k.source_bound))
      ]

let workspace_memory_context_discovered_typ =
  Schema.obj "WorkspaceMemoryContextDiscovered"
    ~fields:
      [ Schema.field "keepers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_context_keeper_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (keepers : Workspace_memory_context.keeper list) ->
            keepers)
      ]

let workspace_memory_context_discovery_failed_typ =
  Schema.obj "WorkspaceMemoryContextDiscoveryFailed"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ detail -> detail)
      ]

let workspace_memory_context_discovery_typ :
    (ctx, [ `WorkspaceMemoryContextDiscovery ]) Schema.abstract_typ =
  Schema.union "WorkspaceMemoryContextDiscovery"

let context_discovery_as_discovered =
  Schema.add_type workspace_memory_context_discovery_typ
    workspace_memory_context_discovered_typ

let context_discovery_as_failed =
  Schema.add_type workspace_memory_context_discovery_typ
    workspace_memory_context_discovery_failed_typ

let workspace_memory_context_typ =
  Schema.obj "WorkspaceMemoryContext"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_context.view) -> v.generated_at)
      ; Schema.field "discovery"
          ~typ:(Schema.non_null workspace_memory_context_discovery_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_context.view) ->
            match v.discovery with
            | Ok keepers -> context_discovery_as_discovered keepers
            | Error detail -> context_discovery_as_failed detail)
      ]

let harness_verdict_decision_typ =
  Schema.enum "HarnessVerdictDecision"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (harness_verdict_decision_name v) ~value:v)
         all_of_harness_verdict_decision)

let harness_model_identity_unobserved_causes_typ =
  Schema.obj "HarnessModelIdentityUnobservedCauses"
    ~fields:
      [ Schema.field "producer"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_model_identity_unobserved_causes) ->
            c.hmi_producer)
      ; Schema.field "evaluator"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_model_identity_unobserved_causes) ->
            c.hmi_evaluator)
      ; Schema.field "both"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_model_identity_unobserved_causes) ->
            c.hmi_both)
      ]

let harness_model_identity_observation_typ =
  Schema.obj "HarnessModelIdentityObservation"
    ~fields:
      [ Schema.field "observedVerdictCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_observed_verdict_count)
      ; Schema.field "unobservedVerdictCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_unobserved_verdict_count)
      ; Schema.field "sameModelIdentityCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_same_model_identity_count)
      ; Schema.field "distinctModelIdentityCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_distinct_model_identity_count)
      ; Schema.field "distinctModelIdentityRate"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_distinct_model_identity_rate)
      ; Schema.field "unobservedCauses"
          ~typ:(Schema.non_null harness_model_identity_unobserved_causes_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_model_identity_observation) ->
            o.hmio_unobserved_causes)
      ]

let harness_gate_count_typ =
  Schema.obj "HarnessGateCount"
    ~fields:
      [ Schema.field "gate"
          ~typ:(Schema.non_null harness_evaluation_gate_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (g : harness_gate_count) -> g.hgc_gate)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (g : harness_gate_count) -> g.hgc_count)
      ]

let harness_calibration_stats_typ =
  Schema.obj "HarnessCalibrationStats"
    ~fields:
      [ Schema.field "totalVerdicts"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_total_verdicts)
      ; Schema.field "approveCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_approve_count)
      ; Schema.field "rejectCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) -> c.hcs_reject_count)
      ; Schema.field "gateDistribution"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null harness_gate_count_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_gate_distribution)
      ; Schema.field "labeledCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_labeled_count)
      ; Schema.field "falsePositiveCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_false_positive_count)
      ; Schema.field "falseNegativeCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_false_negative_count)
      ; Schema.field "agreementRate"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_agreement_rate)
      ; Schema.field "fallbackCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_fallback_count)
      ; Schema.field "verdictsWithGeneratorRuntime"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_verdicts_with_generator_runtime)
      ; Schema.field "distinctRuntimeCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_distinct_runtime_count)
      ; Schema.field "distinctRuntimeRate"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_distinct_runtime_rate)
      ; Schema.field "modelIdentityObservation"
          ~typ:(Schema.non_null harness_model_identity_observation_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_model_identity_observation)
      ; Schema.field "recentFallbackReasons"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_recent_fallback_reasons)
      ; Schema.field "unreadableRecordCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : harness_calibration_stats) ->
            c.hcs_unreadable_record_count)
      ]

(* The runtime setup inventory the TUI Setup screen offers: the integrations a
   runtime can be connected to and the account each official client is signed
   in to. Both come from the typed rows the HTTP projection is built from, so
   the two cannot disagree on a row. *)
let setup_support_name = function
  | Runtime_wizard_inventory.Existing_binding -> "EXISTING_BINDING"
  | Runtime_wizard_inventory.New_connection -> "NEW_CONNECTION"
  | Runtime_wizard_inventory.Unsupported -> "UNSUPPORTED"

let setup_support_typ =
  Schema.enum "SetupSupport"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (setup_support_name v) ~value:v)
         Runtime_wizard_inventory.
           [ Existing_binding; New_connection; Unsupported ])

let setup_integration_origin_name = function
  | Runtime_wizard_inventory.Runtime_config -> "RUNTIME_CONFIG"
  | Runtime_wizard_inventory.Agent_core_catalog -> "AGENT_CORE_CATALOG"
  | Runtime_wizard_inventory.Masc_integration -> "MASC_INTEGRATION"

let setup_integration_origin_typ =
  Schema.enum "SetupIntegrationOrigin"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (setup_integration_origin_name v) ~value:v)
         Runtime_wizard_inventory.
           [ Runtime_config; Agent_core_catalog; Masc_integration ])

let setup_credential_kind_name = function
  | Runtime_wizard_inventory.Credential_env -> "ENV"
  | Runtime_wizard_inventory.Credential_file -> "FILE"
  | Runtime_wizard_inventory.Credential_inline -> "INLINE"
  | Runtime_wizard_inventory.Credential_none -> "NONE"

let setup_credential_kind_typ =
  Schema.enum "SetupCredentialKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (setup_credential_kind_name v) ~value:v)
         Runtime_wizard_inventory.
           [ Credential_env; Credential_file; Credential_inline;
             Credential_none ])

let setup_integration_typ =
  Schema.obj "SetupIntegration"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_wizard_inventory.integration) -> r.id)
      ; Schema.field "displayName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_wizard_inventory.integration) ->
            r.display_name)
      ; Schema.field "protocol"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_wizard_inventory.integration) ->
            r.protocol)
      ; Schema.field "origin"
          ~typ:(Schema.non_null setup_integration_origin_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_wizard_inventory.integration) ->
            r.origin)
      ; Schema.field "setupSupport"
          ~typ:(Schema.non_null setup_support_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_wizard_inventory.integration) ->
            r.setup_support)
      ; Schema.field "enabled"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_wizard_inventory.integration) ->
            r.enabled)
      ; Schema.field "credentialKind"
          ~typ:setup_credential_kind_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_wizard_inventory.integration) ->
            r.credential_kind)
      ; Schema.field "configuredRuntimeIds"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_wizard_inventory.integration) ->
            r.configured_runtime_ids)
      ]

let setup_account_read_typ =
  Schema.obj "SetupAccountRead"
    ~fields:
      [ Schema.field "email"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_account_email.account) ->
            Runtime_account_email.to_string a.email)
      ; Schema.field "plan"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_account_email.account) -> a.plan)
      ]

let setup_account_not_read_typ =
  Schema.obj "SetupAccountNotRead"
    ~fields:
      [ Schema.field "cause"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_account_email.missing) ->
            Runtime_account_email.missing_to_wire m)
      ]

let setup_account_state_typ :
    (ctx, [ `SetupAccountState ]) Schema.abstract_typ =
  Schema.union "SetupAccountState"

let setup_account_as_read =
  Schema.add_type setup_account_state_typ setup_account_read_typ

let setup_account_as_not_read =
  Schema.add_type setup_account_state_typ setup_account_not_read_typ

let setup_account_email_typ =
  Schema.obj "SetupAccountEmail"
    ~fields:
      [ Schema.field "integrationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:
            (fun _ (o : Runtime_account_email.account Runtime_account_email.observation) ->
            o.integration_id)
      ; Schema.field "account"
          ~typ:(Schema.non_null setup_account_state_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ (o : Runtime_account_email.account Runtime_account_email.observation) ->
            match o.email with
            | Ok account -> setup_account_as_read account
            | Error missing -> setup_account_as_not_read missing)
      ]

type setup_inventory_view = {
  setup_default_runtime_id : string option;
  setup_integrations : Runtime_wizard_inventory.integration list;
  setup_account_emails :
    Runtime_account_email.account Runtime_account_email.observation list;
}

let setup_inventory_typ =
  Schema.obj "SetupInventory"
    ~fields:
      [ Schema.field "defaultRuntimeId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : setup_inventory_view) ->
            v.setup_default_runtime_id)
      ; Schema.field "integrations"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null setup_integration_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : setup_inventory_view) -> v.setup_integrations)
      ; Schema.field "accountEmails"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null setup_account_email_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : setup_inventory_view) -> v.setup_account_emails)
      ]

let harness_health_overview_typ =
  Schema.obj "HarnessHealthOverview"
    ~fields:
      [ Schema.field "evaluatorStatus"
          ~typ:(Schema.non_null harness_rail_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_health_overview) ->
            o.hho_evaluator_status)
      ; Schema.field "lastSignalAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_health_overview) -> o.hho_last_signal_at)
      ; Schema.field "staleAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_health_overview) -> o.hho_stale_at)
      ; Schema.field "fallbackRatio"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : harness_health_overview) -> o.hho_fallback_ratio)
      ]

let harness_verdict_row_typ =
  Schema.obj "HarnessVerdictRow"
    ~fields:
      [ Schema.field "timestamp"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_timestamp)
      ; Schema.field "taskId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_task_id)
      ; Schema.field "taskTitle"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_task_title)
      ; Schema.field "agentName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_agent_name)
      ; Schema.field "gate"
          ~typ:(Schema.non_null harness_evaluation_gate_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_gate)
      ; Schema.field "decision"
          ~typ:(Schema.non_null harness_verdict_decision_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_decision)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_reason)
      ; Schema.field "evaluatorRuntime"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_evaluator_runtime)
      ; Schema.field "fallbackReason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_fallback_reason)
      ; Schema.field "notesHash"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : harness_verdict_row) -> r.hvr_notes_hash)
      ]

let harness_verdict_key_codec :
    (float * string * string * string * string)
    Graphql_relay_connection.key_codec =
  {
    prefix = "HarnessVerdict";
    encode_key =
      (fun (ts, task_id, notes_hash, agent_name, evaluator_runtime) ->
        Yojson.Safe.to_string
          (`List
            [
              `String (encode_float_bits_hex ts);
              `String task_id;
              `String notes_hash;
              `String agent_name;
              `String evaluator_runtime;
            ]));
    decode_key =
      (fun raw ->
        match Yojson.Safe.from_string raw with
        | exception Yojson.Json_error _ ->
            Error "Invalid HarnessVerdict cursor JSON"
        | `List
            [
              `String ts_hex;
              `String task_id;
              `String notes_hash;
              `String agent_name;
              `String evaluator_runtime;
            ] ->
            (match decode_float_bits_hex ts_hex with
             | Error _ as err -> err
             | Ok ts ->
                 Ok (ts, task_id, notes_hash, agent_name, evaluator_runtime))
        | _ -> Error "Invalid HarnessVerdict cursor tuple");
    equal_key = (fun k1 k2 -> compare_harness_verdict_key k1 k2 = 0);
    compare_key = compare_harness_verdict_key;
  }

let harness_verdict_key (r : harness_verdict_row) =
  ( r.hvr_timestamp,
    r.hvr_task_id,
    r.hvr_notes_hash,
    r.hvr_agent_name,
    r.hvr_evaluator_runtime )

let harness_verdict_connection_typ =
  make_connection_typ ~prefix:"HarnessVerdict"
    ~total_count_doc:
      "Count of recent verdicts in this snapshot's recentVerdicts window, \
       distinct from HarnessCalibrationStats.totalVerdicts across the full \
       scan window."
    harness_verdict_row_typ

(* What a terminal reader starts with, from the [tui] table of runtime.toml. Only
   the settings the TUI reads are exposed; [language] is the stored word and the
   reader reports one it does not know. *)
let tui_preferences_typ =
  Schema.obj "TuiPreferences"
    ~fields:
      [ Schema.field "theme"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.theme)
      ; Schema.field "language"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.language)
      ; Schema.field "boardSort"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.board_sort)
      ; Schema.field "reduceMotion"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.reduce_motion)
      ; Schema.field "hintsVisible"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.hints_visible)
      ; Schema.field "coalesceQueuedInput"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) ->
            s.coalesce_queued_input)
      ; Schema.field "sendOnStop"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.send_on_stop)
      ; Schema.field "audioInputDevice"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.audio_input_device)
      ; Schema.field "peleTimeoutS"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.pele_timeout_s)
      ]

(* The month the TUI Keepers and Runtime screens total per Keeper: turns,
   spend, tool calls, and the fleet row. The month is the server's current
   UTC month. The roster flag the REST route adds per row is not part of
   this type; the TUI does not read it. *)
let keeper_efficiency_window_kind_name = function
  | Keeper_efficiency.Month_mtd -> "MONTH_MTD"
  | Keeper_efficiency.Month_complete -> "MONTH_COMPLETE"

let keeper_efficiency_window_kind_typ =
  Schema.enum "KeeperEfficiencyWindowKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (keeper_efficiency_window_kind_name v) ~value:v)
         Keeper_efficiency.all_of_window_kind)

let keeper_efficiency_row_typ =
  Schema.obj "KeeperEfficiencyRow"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.keeper)
      ; Schema.field "turns"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.turns)
      ; Schema.field "inputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.input_tokens)
      ; Schema.field "outputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.output_tokens)
      ; Schema.field "cacheReadTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_read_tokens)
      ; Schema.field "cacheCreationTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_creation_tokens)
      ; Schema.field "cachePairedReadTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_paired_read_tokens)
      ; Schema.field "cachePairedInputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_paired_input_tokens)
      ; Schema.field "cacheHitPct"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_hit_pct)
      ; Schema.field "costUsd"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.cost_usd)
      ; Schema.field "costComplete"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cost_complete)
      ; Schema.field "calls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.calls)
      ; Schema.field "failed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.failed)
      ; Schema.field "deferred"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.deferred)
      ; Schema.field "toolMs"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.tool_ms)
      ]

let keeper_efficiency_fleet_typ =
  Schema.obj "KeeperEfficiencyFleet"
    ~fields:
      [ Schema.field "turnsTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_efficiency.fleet) -> f.turns_total)
      ; Schema.field "callsPerTurn"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_efficiency.fleet) -> f.calls_per_turn)
      ; Schema.field "toolSPerTurn"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_efficiency.fleet) -> f.tool_s_per_turn)
      ; Schema.field "outputTokensPerTurn"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_efficiency.fleet) ->
            f.output_tokens_per_turn)
      ; Schema.field "inputTokensPerTurn"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_efficiency.fleet) ->
            f.input_tokens_per_turn)
      ; Schema.field "costUsdPerTurn"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_efficiency.fleet) -> f.cost_usd_per_turn)
      ; Schema.field "costComplete"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_efficiency.fleet) -> f.cost_complete)
      ; Schema.field "cacheHitPct"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_efficiency.fleet) -> f.cache_hit_pct)
      ]

let keeper_efficiency_month_typ =
  Schema.obj "KeeperEfficiencyMonth"
    ~fields:
      [ Schema.field "month"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.month)
      ; Schema.field "windowKind"
          ~typ:(Schema.non_null keeper_efficiency_window_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) ->
            Keeper_efficiency.window_kind_of_view v)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.generated_at)
      ; Schema.field "daysCovered"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.days_covered)
      ; Schema.field "fleet"
          ~typ:(Schema.non_null keeper_efficiency_fleet_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.fleet)
      ; Schema.field "keepers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_efficiency_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.keepers)
      ]

(* The cost window [GET /api/v1/dashboard/keeper-costs] answers: one row per
   Keeper with the token, cache, latency and cost summaries and how many
   samples reported, gave null, or could not be read. A sum or percentile is
   null when no sample in the window reported it. The per-row read state and
   reconciliation note remain REST-only. *)
let keeper_cost_sample_counts_typ =
  Schema.obj "KeeperCostSampleCounts"
    ~fields:
      [ Schema.field "reported"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Keeper_cost_view.sample_counts) -> c.reported)
      ; Schema.field "unreported"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Keeper_cost_view.sample_counts) -> c.unreported)
      ; Schema.field "unread"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Keeper_cost_view.sample_counts) -> c.unread)
      ]

let keeper_cost_row_typ =
  Schema.obj "KeeperCostRow"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.keeper_name)
      ; Schema.field "sampleCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.sample_count)
      ; Schema.field "totalTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.total_tokens)
      ; Schema.field "totalCostUsd" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.total_cost_usd)
      ; Schema.field "tokensSamples"
          ~typ:(Schema.non_null keeper_cost_sample_counts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.tokens_samples)
      ; Schema.field "costSamples"
          ~typ:(Schema.non_null keeper_cost_sample_counts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.cost_samples)
      ; Schema.field "totalInputTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.total_input_tokens)
      ; Schema.field "totalOutputTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.total_output_tokens)
      ; Schema.field "p50LatencyMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.p50_latency_ms)
      ; Schema.field "p95LatencyMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.p95_latency_ms)
      ; Schema.field "cacheReadTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.cache_read_tokens)
      ; Schema.field "cacheCreationTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.cache_creation_tokens)
      ; Schema.field "cacheHitPct" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.cache_hit_pct)
      ]

(* The tool-call series as [Tool_metrics_series] holds it, with per-bucket and
   window totals, failure-class counts, and top tools by time. The bucket width
   and viewer clock offset are what the caller asked for, so the answer does
   not repeat them. *)
let tool_series_width_name = function
  | Tool_metrics_series.Hour -> "HOUR"
  | Tool_metrics_series.Day -> "DAY"

let tool_series_width_arg_typ =
  Arg.enum "ToolSeriesWidth"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (tool_series_width_name v) ~value:v)
         Tool_metrics_series.all_of_width)

let tool_series_failure_classes_typ =
  Schema.obj "ToolSeriesFailureClasses"
    ~fields:
      [ Schema.field "dependencyUnavailable"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.dependency_unavailable)
      ; Schema.field "policyRejection"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.policy_rejection)
      ; Schema.field "runtimeFailure"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.runtime_failure)
      ; Schema.field "workflowRejection"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.workflow_rejection)
      ; Schema.field "operatorCancelled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.operator_cancelled)
      ]

let tool_series_stat_typ =
  Schema.obj "ToolSeriesStat"
    ~fields:
      [ Schema.field "callCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.stat) -> s.call_count)
      ; Schema.field "failureCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.stat) -> s.failure_count)
      ; Schema.field "failureClasses"
          ~typ:(Schema.non_null tool_series_failure_classes_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.stat) -> s.failure_classes)
      ; Schema.field "failureUnclassifiedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.stat) ->
            s.failure_unclassified_count)
      ; Schema.field "deferredCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.stat) -> s.deferred_count)
      ; Schema.field "totalMs"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.stat) -> s.total_ms)
      ; Schema.field "p50Ms" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.stat) -> s.p50_ms)
      ; Schema.field "p95Ms" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.stat) -> s.p95_ms)
      ; Schema.field "maxMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.stat) -> s.max_ms)
      ]

let tool_series_tool_usage_typ =
  Schema.obj "ToolSeriesToolUsage"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Tool_metrics_series.tool_usage) -> u.name)
      ; Schema.field "usage"
          ~typ:(Schema.non_null tool_series_stat_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Tool_metrics_series.tool_usage) -> u.usage)
      ]

let tool_series_bucket_typ =
  Schema.obj "ToolSeriesBucket"
    ~fields:
      [ Schema.field "start"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) -> b.start)
      ; Schema.field "callCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) ->
            b.summary.call_count)
      ; Schema.field "failureCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) ->
            b.summary.failure_count)
      ; Schema.field "deferredCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) ->
            b.summary.deferred_count)
      ; Schema.field "p95Ms" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) -> b.summary.p95_ms)
      ; Schema.field "failureClasses"
          ~typ:(Schema.non_null tool_series_failure_classes_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) ->
            b.summary.failure_classes)
      ; Schema.field "failureUnclassifiedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) ->
            b.summary.failure_unclassified_count)
      ; Schema.field "totalMs"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) ->
            b.summary.total_ms)
      ; Schema.field "p50Ms" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) -> b.summary.p50_ms)
      ; Schema.field "maxMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (b : Tool_metrics_series.bucket) -> b.summary.max_ms)
      ]

let tool_series_typ =
  Schema.obj "ToolSeries"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) ->
            snd (Tool_metrics_series.window_bounds s.window))
      ; Schema.field "buckets"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null tool_series_bucket_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) -> s.buckets)
      ; Schema.field "windowSince"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) ->
            fst (Tool_metrics_series.window_bounds s.window))
      ; Schema.field "total"
          ~typ:(Schema.non_null tool_series_stat_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) -> s.total)
      ; Schema.field "topByTime"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null tool_series_tool_usage_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) -> s.top_by_time)
      ]

(* The REST route reads the last 24 hours when no span is given. *)
let tool_series_default_since_hours = 24

(* The per-model inference metrics as [Model_inference_metrics.aggregate] holds
   them. Only the fields the TUI Models view reads are listed; the dashboard
   reads the REST body, which carries the rest. A model is named by its public
   runtime-lane label, as the REST body names it: the concrete model identifier
   stays internal. The buckets and the cached-input pair are the types
   [Query.runtimeMetrics] already answers. *)
let models_metrics_model_typ =
  Schema.obj "ModelsMetricsModel"
    ~fields:
      [ Schema.field "modelId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            Model_inference_metrics.public_runtime_lane_label s.model_id)
      ; Schema.field "entryCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.entry_count)
      ; Schema.field "successCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.success_count)
      ; Schema.field "errorCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.error_count)
      ; Schema.field "avgTokPerSec" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.avg_tok_per_sec)
      ; Schema.field "p50LatencyMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.p50_latency_ms)
      ; Schema.field "p95LatencyMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.p95_latency_ms)
      ; Schema.field "totalInputTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_input_tokens)
      ; Schema.field "totalOutputTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_output_tokens)
      ; Schema.field "totalCacheReadTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_cache_read_tokens)
      ; Schema.field "totalCacheCreationTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_cache_creation_tokens)
      ; Schema.field "cachedInput"
          ~typ:runtime_metrics_cached_input_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.cached_input)
      ; Schema.field "totalCostUsd" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_cost_usd)
      ; Schema.field "totalToolCalls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_tool_calls)
      ; Schema.field "buckets"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_metrics_bucket_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.buckets)
      ]

let models_metrics_typ =
  Schema.obj "ModelsMetrics"
    ~fields:
      [ Schema.field "windowMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) ->
            a.window_minutes)
      ; Schema.field "bucketMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) ->
            a.bucket_minutes)
      ; Schema.field "totalEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) ->
            a.total_entries)
      ; Schema.field "totalErrorEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) ->
            a.total_error_entries)
      ; Schema.field "models"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null models_metrics_model_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) -> a.models)
      ]

let keeper_cost_window_typ =
  Schema.obj "KeeperCostWindow"
    ~fields:
      [ Schema.field "windowMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_cost_view.t) -> v.window_minutes)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_cost_view.t) -> v.generated_at)
      ; Schema.field "keepers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_cost_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_cost_view.t) -> v.keepers)
      ]

(* What gateways said the requests of one Keeper spent, per billing label the
   gateway sent. [requestsWithAllowance] counts the requests that carried an
   allowance; this schema does not say which labels should. *)
(* A read of the dated ledger files can fail on a file that will not open. The
   field reports that as its error, as it reports the reader's own [Error]. *)
let ledger_read_result (read : unit -> ('a, string) result) =
  try read () |> Result.map_error Gql_field_error.failed with
  | Sys_error detail -> Error (Gql_field_error.Failed detail)
  | Unix.Unix_error (err, op, arg) ->
      Error
        (Gql_field_error.Failed
           (Printf.sprintf "%s(%s): %s" op arg (Unix.error_message err)))

let keeper_gateway_spend_row_typ =
  Schema.obj "KeeperGatewaySpendRow"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) -> r.keeper)
      ; Schema.field "billingSource"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) ->
            r.billing_source)
      ; Schema.field "requests"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) ->
            r.requests)
      ; Schema.field "requestsWithAllowance"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) ->
            r.requests_with_allowance)
      ; Schema.field "allowanceUsd"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) ->
            r.allowance_usd)
      ]

let keeper_gateway_spend_window_typ =
  Schema.obj "KeeperGatewaySpendWindow"
    ~fields:
      [ Schema.field "firstDay"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_efficiency.Gateway_spend.window) ->
            w.first_day)
      ; Schema.field "lastDay"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_efficiency.Gateway_spend.window) ->
            w.last_day)
      ; Schema.field "daysWithRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_efficiency.Gateway_spend.window) ->
            w.days_with_rows)
      ; Schema.field "rows"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_gateway_spend_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_efficiency.Gateway_spend.window) ->
            w.rows)
      ]

(* The runtime reachability probe as [Runtime_probe_view] holds it. Only the
   fields a client reads are listed here; the view carries the rest for the
   REST body. [force] on the query asks for a new probe and never waits for it. *)
let runtime_probe_status_name = function
  | Runtime_probe_view.Healthy -> "OK"
  | Runtime_probe_view.Idle -> "IDLE"
  | Runtime_probe_view.Degraded -> "DEGRADED"
  | Runtime_probe_view.Unavailable -> "UNAVAILABLE"
  | Runtime_probe_view.Unreachable -> "UNREACHABLE"
  | Runtime_probe_view.Warming_up -> "WARMING_UP"

let runtime_probe_status_typ =
  Schema.enum "RuntimeProbeStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_probe_status_name v) ~value:v)
         Runtime_probe_view.all_of_probe_status)

let runtime_probe_refresh_state_name = function
  | Runtime_probe_view.Refresh_fresh -> "FRESH"
  | Runtime_probe_view.Refresh_recent -> "RECENT"
  | Runtime_probe_view.Refresh_served_stale -> "SERVED_STALE"
  | Runtime_probe_view.Refresh_warming_up -> "WARMING_UP"

let runtime_probe_refresh_state_typ =
  Schema.enum "RuntimeProbeRefreshState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (runtime_probe_refresh_state_name v) ~value:v)
         Runtime_probe_view.all_of_refresh_state)

let runtime_probe_transport_name = function
  | Runtime_probe_view.Http -> "HTTP"
  | Runtime_probe_view.Cli -> "CLI"

let runtime_probe_transport_typ =
  Schema.enum "RuntimeProbeTransport"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_probe_transport_name v) ~value:v)
         Runtime_probe_view.all_of_transport)

let runtime_provider_probe_status_name = function
  | Runtime_probe_view.Reachable -> "REACHABLE"
  | Runtime_probe_view.Auth_failed -> "AUTH_FAILED"
  | Runtime_probe_view.Endpoint_not_found -> "ENDPOINT_NOT_FOUND"
  | Runtime_probe_view.Server_error -> "SERVER_ERROR"
  | Runtime_probe_view.Http_error -> "HTTP_ERROR"
  | Runtime_probe_view.Skipped_cli -> "SKIPPED_CLI"
  | Runtime_probe_view.Skipped_native_auth -> "SKIPPED_NATIVE_AUTH"
  | Runtime_probe_view.Refused -> "REFUSED"
  | Runtime_probe_view.Invalid_execution_transport ->
      "INVALID_EXECUTION_TRANSPORT"
  | Runtime_probe_view.Invalid_endpoint -> "INVALID_ENDPOINT"
  | Runtime_probe_view.Missing_auth -> "MISSING_AUTH"
  | Runtime_probe_view.Network_error -> "NETWORK_ERROR"

let runtime_provider_probe_status_typ =
  Schema.enum "RuntimeProviderProbeStatus"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (runtime_provider_probe_status_name v) ~value:v)
         Runtime_probe_view.all_of_provider_status)

let runtime_probe_summary_typ =
  Schema.obj "RuntimeProbeSummary"
    ~fields:
      [ Schema.field "runtimes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_probe_view.summary) -> s.runtimes)
      ; Schema.field "probed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_probe_view.summary) -> s.probed)
      ; Schema.field "reachable"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_probe_view.summary) -> s.reachable)
      ; Schema.field "failed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_probe_view.summary) -> s.failed)
      ; Schema.field "skipped"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_probe_view.summary) -> s.skipped)
      ; Schema.field "defaultRuntimeId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_probe_view.summary) ->
            s.default_runtime_id)
      ]

let runtime_provider_probe_typ =
  Schema.obj "RuntimeProviderProbe"
    ~fields:
      [ Schema.field "runtimeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.provider) -> p.runtime_id)
      ; Schema.field "transport"
          ~typ:(Schema.non_null runtime_probe_transport_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.provider) -> p.transport)
      ; Schema.field "status"
          ~typ:(Schema.non_null runtime_provider_probe_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.provider) -> p.status)
      ; Schema.field "reachable" ~typ:Schema.bool ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.provider) ->
            Runtime_probe_view.provider_reachable p)
      ; Schema.field "httpStatus" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.provider) -> p.http_status)
      ; Schema.field "latencyMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.provider) -> p.latency_ms)
      ; Schema.field "error" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.provider) -> p.error)
      ; Schema.field "checkedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.provider) -> p.checked_at)
      ]

let runtime_probe_findings_typ =
  Schema.obj "RuntimeProbeFindings"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null runtime_probe_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.probe) -> p.status)
      ; Schema.field "probeOk"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.probe) -> p.probe_ok)
      ; Schema.field "summary"
          ~typ:(Schema.non_null runtime_probe_summary_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.probe) -> p.summary)
      ; Schema.field "providers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_provider_probe_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.probe) -> p.providers)
      ; Schema.field "errors"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.probe) -> p.errors)
      ; Schema.field "observations"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.probe) -> p.observations)
      ; Schema.field "limitations"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_probe_view.probe) -> p.limitations)
      ]

let runtime_probe_typ =
  Schema.obj "RuntimeProbe"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Runtime_probe_view.envelope) -> e.generated_at)
      ; Schema.field "cacheTtlSec"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Runtime_probe_view.envelope) -> e.cache_ttl_sec)
      ; Schema.field "cacheAgeSec" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (e : Runtime_probe_view.envelope) -> e.cache_age_sec)
      ; Schema.field "cacheHit"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Runtime_probe_view.envelope) -> e.cache_hit)
      ; Schema.field "refreshState"
          ~typ:(Schema.non_null runtime_probe_refresh_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Runtime_probe_view.envelope) -> e.refresh_state)
      ; Schema.field "probe"
          ~typ:(Schema.non_null runtime_probe_findings_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Runtime_probe_view.envelope) -> e.probe)
      ]

(* One Keeper's tool-call log as [Keeper_tool_call_view] reads it. A row's
   result is one enum: the record's execution disposition when it has one, its
   wire outcome otherwise. [inputJson] is the tool's arguments as JSON text:
   they have no schema of their own. *)
let keeper_tool_call_outcome_name = function
  | Keeper_tool_call_view.Succeeded -> "SUCCEEDED"
  | Keeper_tool_call_view.Deferred -> "DEFERRED"
  | Keeper_tool_call_view.Failed -> "FAILED"
  | Keeper_tool_call_view.Unsettled -> "UNSETTLED"
  | Keeper_tool_call_view.Malformed -> "MALFORMED"

let keeper_tool_call_outcome_typ =
  Schema.enum "KeeperToolCallOutcome"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (keeper_tool_call_outcome_name v) ~value:v)
         Keeper_tool_call_view.all_of_outcome)

let keeper_tool_failure_class_name = function
  | Keeper_tool_call_view.Dependency_unavailable -> "DEPENDENCY_UNAVAILABLE"
  | Keeper_tool_call_view.Policy_rejection -> "POLICY_REJECTION"
  | Keeper_tool_call_view.Runtime_failure -> "RUNTIME_FAILURE"
  | Keeper_tool_call_view.Workflow_rejection -> "WORKFLOW_REJECTION"
  | Keeper_tool_call_view.Operator_cancelled -> "OPERATOR_CANCELLED"

let keeper_tool_failure_class_typ =
  Schema.enum "KeeperToolFailureClass"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (keeper_tool_failure_class_name v) ~value:v)
         Keeper_tool_call_view.all_of_failure_class)

let keeper_tool_execution_mode_name = function
  | Keeper_tool_call_view.Concurrent -> "CONCURRENT"
  | Keeper_tool_call_view.Serial -> "SERIAL"

let keeper_tool_execution_mode_typ =
  Schema.enum "KeeperToolExecutionMode"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (keeper_tool_execution_mode_name v) ~value:v)
         Keeper_tool_call_view.all_of_execution_mode)

let keeper_tool_call_line_range_typ =
  Schema.obj "KeeperToolCallLineRange"
    ~fields:
      [ Schema.field "startLine"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.line_range) -> r.start_line)
      ; Schema.field "endLine"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.line_range) -> r.end_line)
      ]

let keeper_tool_call_file_target_typ =
  Schema.obj "KeeperToolCallFileTarget"
    ~fields:
      [ Schema.field "path"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_tool_call_view.file_target) -> t.path)
      ; Schema.field "lines" ~typ:keeper_tool_call_line_range_typ ~args:Arg.[]
          ~resolve:(fun _ (t : Keeper_tool_call_view.file_target) -> t.lines)
      ]

let keeper_tool_call_typ =
  Schema.obj "KeeperToolCall"
    ~fields:
      [ Schema.field "ts"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.ts)
      ; Schema.field "tool"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.tool)
      ; Schema.field "executionId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.execution_id)
      ; Schema.field "toolUseId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.tool_use_id)
      ; Schema.field "turnKind" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.turn_kind)
      ; Schema.field "durationMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.duration_ms)
      ; Schema.field "outcome"
          ~typ:(Schema.non_null keeper_tool_call_outcome_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.outcome)
      ; Schema.field "failureClass" ~typ:keeper_tool_failure_class_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.failure_class)
      ; Schema.field "executionMode" ~typ:keeper_tool_execution_mode_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.execution_mode)
      ; Schema.field "batchIndex" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.batch_index)
      ; Schema.field "batchSize" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.batch_size)
      ; Schema.field "definitionSource" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.definition_source)
      ; Schema.field "inputJson"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.input_json)
      ; Schema.field "output"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.output)
      ; Schema.field "resultBytes" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.result_bytes)
      ; Schema.field "truncatedTo" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.truncated_to)
      ; Schema.field "fileTarget" ~typ:keeper_tool_call_file_target_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_tool_call_view.row) -> r.file_target)
      ]

(* [staleReason] is null when the source is not stale, as in
   [KeeperToolStats]. *)
let keeper_tool_calls_typ =
  Schema.obj "KeeperToolCalls"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) -> p.keeper)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) -> p.count)
      ; Schema.field "health"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) -> p.status.health)
      ; Schema.field "staleReason" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) ->
            if p.status.stale_reason = "" then None
            else Some p.status.stale_reason)
      ; Schema.field "calls"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_tool_call_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_call_view.page) -> p.rows)
      ]

(* The failed turns behind a Pulse chip (RFC #60658 §3.5). A cause's name is
   its stored label in capitals, so the enum and the decision row cannot
   drift apart. *)
let keeper_turn_failure_cause_typ =
  Schema.enum "KeeperTurnFailureCause"
    ~values:
      (List.map
         (fun cause ->
           Schema.enum_value
             (String.uppercase_ascii (Keeper_turn_failure_cause.to_wire cause))
             ~value:cause)
         Keeper_turn_failure_cause.all)

let keeper_failed_turn_typ =
  Schema.obj "KeeperFailedTurn"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.keeper_name)
      ; Schema.field "at"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.at)
      ; Schema.field "traceId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.trace_id)
      ; Schema.field "turnId" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.turn_id)
      ; Schema.field "cause"
          ~typ:(Schema.non_null keeper_turn_failure_cause_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.cause)
      ; Schema.field "executedRuntimeId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.executed_runtime_id)
      ; Schema.field "error" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_failed_turns.row) -> r.error)
      ]

type keeper_failed_turns_answer = {
  failed_turns_window_start : float;
  failed_turns_rows : Keeper_failed_turns.row list;  (** Newest first. *)
  failed_turns_unreadable_rows : int;
  failed_turns_without_cause : int;
  failed_turns_pulse_failed : int;
  failed_turns_known_since : (string * float) list;
  failed_turns_hidden_keepers : int;
}

let keeper_failed_turns_known_since_typ =
  Schema.obj "KeeperFailedTurnsKnownSince"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (keeper, _) -> keeper)
      ; Schema.field "knownSince"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (_, known_since) -> known_since)
      ]

let keeper_failed_turns_typ =
  Schema.obj "KeeperFailedTurns"
    ~fields:
      [ Schema.field "windowStart"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_window_start)
      ; Schema.field "turns"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_failed_turn_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_rows)
      ; Schema.field "unreadableRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_unreadable_rows)
      ; Schema.field "failedRowsWithoutCause"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_without_cause)
      ; Schema.field "pulseFailedTurns"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_pulse_failed)
      ; Schema.field "knownSince"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_failed_turns_known_since_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_known_since)
      ; Schema.field "hiddenKeepers"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ a -> a.failed_turns_hidden_keepers)
      ]

(* The requested Keepers the caller may read are read; the rest are counted
   in [hiddenKeepers], not dropped in silence. [pulseFailedTurns] is what the
   live Pulse counts as failed for the same Keepers, window and [now], so the
   rows and the counts compare with it at one moment; a Keeper with no pulse
   adds nothing, as its chip shows nothing. A decision log that exists but
   cannot be read fails the answer and names its Keeper: its failed turns are
   unknown, and an answer without them would read as fewer failures. *)
let read_keeper_failed_turns (live : live_ctx) keepers =
  match live.reads_keeper with
  | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
  | Some reads_keeper -> (
      let readable, hidden =
        List.partition reads_keeper (List.sort_uniq String.compare keepers)
      in
      match
        List.find_opt (fun keeper -> not (Keeper_config.validate_name keeper)) readable
      with
      | Some invalid ->
          Error (Gql_field_error.Failed (Keeper_config.invalid_name_error invalid))
      | None ->
          let now = Time_compat.now () in
          let readings =
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                List.map
                  (fun keeper_name ->
                    ( keeper_name
                    , Keeper_failed_turns.read ~config:live.workspace_config ~now
                        ~keeper_name ))
                  readable)
          in
          let read, failed =
            List.partition_map
              (fun (keeper, reading) ->
                match reading with
                | Ok (r : Keeper_failed_turns.reading) -> Either.Left (keeper, r)
                | Error exn_class ->
                    Either.Right
                      (Printf.sprintf "%s (%s)" keeper
                         (Keeper_memory_recall_exn_class.to_label exn_class)))
              readings
          in
          match failed with
          | _ :: _ ->
              Error
                (Gql_field_error.Failed
                   ("decision log unreadable: " ^ String.concat ", " failed))
          | [] ->
              let sum f =
                List.fold_left (fun total (_, r) -> total + f r) 0 read
              in
              Ok
                {
                  failed_turns_window_start = Keeper_failed_turns.window_start ~now;
                  failed_turns_rows =
                    List.concat_map (fun (_, (r : Keeper_failed_turns.reading)) -> r.rows) read
                    |> List.stable_sort (fun (a : Keeper_failed_turns.row) b ->
                           Float.compare b.at a.at);
                  failed_turns_unreadable_rows =
                    sum (fun (r : Keeper_failed_turns.reading) -> r.unreadable_rows);
                  failed_turns_without_cause =
                    sum (fun (r : Keeper_failed_turns.reading) ->
                        r.failed_rows_without_cause);
                  failed_turns_pulse_failed =
                    List.fold_left
                      (fun total (keeper_name, _) ->
                        match
                          Keeper_turn_pulse.get
                            ~base_path:live.workspace_config.base_path ~keeper_name
                        with
                        | Some pulse ->
                            total + Keeper_turn_pulse.failed_in_window ~now pulse
                        | None -> total)
                      0 read;
                  failed_turns_known_since =
                    List.map
                      (fun (keeper, (r : Keeper_failed_turns.reading)) ->
                        (keeper, r.known_since))
                      read;
                  failed_turns_hidden_keepers = List.length hidden;
                })

let harness_health_snapshot_typ =
  Schema.obj "HarnessHealthSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) -> s.hhs_generated_at)
      ; Schema.field "scopeNote"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) -> s.hhs_scope_note)
      ; Schema.field "overview"
          ~typ:(Schema.non_null harness_health_overview_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) -> s.hhs_overview)
      ; Schema.field "calibration"
          ~typ:(Schema.non_null harness_calibration_stats_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) -> s.hhs_calibration)
      ; Schema.field "recentVerdicts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null harness_verdict_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) ->
            s.hhs_recent_verdicts)
      ; Schema.field "recentVerdictsUnreadableCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : harness_health_snapshot) ->
            s.hhs_recent_verdicts_unreadable_count)
      ; keyset_connection_field
          ~doc:
            "Relay cursor connection over this snapshot's recentVerdicts \
             window, ordered deterministically newest-first with keyset \
             cursors; totalCount reflects the recentVerdicts window, not \
             HarnessCalibrationStats.totalVerdicts."
          ~name:"recentVerdictsConnection" ~codec:harness_verdict_key_codec
          ~key_of:harness_verdict_key ~map_node:Fun.id
          ~conn_typ:harness_verdict_connection_typ
          ~items:(fun (s : harness_health_snapshot) -> s.hhs_recent_verdicts)
      ]

(* The Gate's tool-rejection counts and approval queue summary over a window.
   A queue whose store cannot be read is its own union member: reporting it as
   an empty queue would hide the reset the operator has to do. *)
let gate_tool_rejection_typ =
  Schema.obj "GateToolRejection"
    ~fields:
      [ Schema.field "tool"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((tool, _, _) : string * string * int) -> tool)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, reason, _) : string * string * int) -> reason)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, _, count) : string * string * int) -> count)
      ]

let gate_approval_queue_typ =
  Schema.obj "GateApprovalQueue"
    ~fields:
      [ Schema.field "depth"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Keeper_gate_tool_events.approval_summary) ->
            q.depth)
      ; Schema.field "p50WaitSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (q : Keeper_gate_tool_events.approval_summary) ->
            q.p50_wait_sec)
      ; Schema.field "p95WaitSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (q : Keeper_gate_tool_events.approval_summary) ->
            q.p95_wait_sec)
      ; Schema.field "oldestPendingSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (q : Keeper_gate_tool_events.approval_summary) ->
            q.oldest_pending_sec)
      ]

let gate_approval_queue_unavailable_typ =
  Schema.obj "GateApprovalQueueUnavailable"
    ~fields:
      [ Schema.field "title"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : Keeper_approval_queue_result.storage_error) ->
            Keeper_approval_queue_result.approval_queue_unavailable_title)
      ; Schema.field "operatorDetail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_approval_queue_result.storage_error) ->
            Keeper_approval_queue_result.storage_error_to_string e)
      ]

let gate_approval_queue_result_typ :
    (ctx, [ `GateApprovalQueueResult ]) Schema.abstract_typ =
  Schema.union "GateApprovalQueueResult"

let gate_approval_queue_as_queue =
  Schema.add_type gate_approval_queue_result_typ gate_approval_queue_typ

let gate_approval_queue_as_unavailable =
  Schema.add_type gate_approval_queue_result_typ
    gate_approval_queue_unavailable_typ

let gate_tool_events_typ =
  Schema.obj "GateToolEvents"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_gate_tool_events.t) ->
            e.generated_at)
      ; Schema.field "windowMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_gate_tool_events.t) ->
            e.window_minutes)
      ; Schema.field "toolRejections"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null gate_tool_rejection_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_gate_tool_events.t) ->
            e.tool_rejections)
      ; Schema.field "approvalQueue"
          ~typ:(Schema.non_null gate_approval_queue_result_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_gate_tool_events.t) ->
            match e.approval_queue with
            | Ok summary -> gate_approval_queue_as_queue summary
            | Error error -> gate_approval_queue_as_unavailable error)
      ]

(* [Query.gateToolEvents(windowMinutes:)]: absent means one hour, and a value
   outside the bounds is clamped to them, as the REST route it replaces did. *)
let gate_tool_events_default_window_minutes = 60
let gate_tool_events_min_window_minutes = 5
let gate_tool_events_max_window_minutes = 1440

let gate_tool_events_window_minutes = function
  | None -> gate_tool_events_default_window_minutes
  | Some minutes ->
      Int.max gate_tool_events_min_window_minutes
        (Int.min gate_tool_events_max_window_minutes minutes)

(* [Query.toolQuality]: the success rate of the Keeper tool calls in the
   ledger, over the last [n] calls or the last [windowHours] hours; a window
   wins when both are given, as on the REST route it replaces. *)
module Tool_quality = Dashboard_http_tool_quality

type tool_quality_sampling_kind =
  | Tool_quality_recent_n
  | Tool_quality_window_hours

let tool_quality_sampling_kind_of = function
  | Tool_quality.Recent_n _ -> Tool_quality_recent_n
  | Tool_quality.Window_hours _ -> Tool_quality_window_hours

let tool_quality_sampling_typ =
  Schema.enum "ToolQualitySampling"
    ~values:
      [ Schema.enum_value "RECENT_N" ~value:Tool_quality_recent_n
      ; Schema.enum_value "WINDOW_HOURS" ~value:Tool_quality_window_hours
      ]

let tool_quality_rate_typ =
  Schema.obj "ToolQualityRate"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_quality.Summary.rate_row) -> r.name)
      ; Schema.field "calls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_quality.Summary.rate_row) -> r.calls)
      ; Schema.field "successPct"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_quality.Summary.rate_row) ->
            r.success_pct)
      ]

let tool_quality_tool_typ =
  Schema.obj "ToolQualityTool"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) -> t.rate.name)
      ; Schema.field "calls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) -> t.rate.calls)
      ; Schema.field "successPct"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) ->
            t.rate.success_pct)
      ; Schema.field "avgMs"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) -> t.avg_ms)
      ; Schema.field "outputTruncatedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) ->
            t.output_truncated_count)
      ; Schema.field "avgOutputChars"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) ->
            t.avg_output_chars)
      ]

let tool_quality_failure_category_typ =
  Schema.obj "ToolQualityFailureCategory"
    ~fields:
      [ Schema.field "category"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Tool_quality.Summary.failure_row) -> f.category)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Tool_quality.Summary.failure_row) -> f.count)
      ]

let tool_quality_typ =
  Schema.obj "ToolQuality"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.generated_at)
      ; Schema.field "sampling"
          ~typ:(Schema.non_null tool_quality_sampling_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) ->
            tool_quality_sampling_kind_of q.sampling)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.total)
      ; Schema.field "success"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.success)
      ; Schema.field "failure"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.failure)
      ; Schema.field "deferred"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.deferred)
      ; Schema.field "unsettled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.unsettled)
      ; Schema.field "malformed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.malformed)
      ; Schema.field "successRate"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.success_rate)
      ; Schema.field "byTool"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null tool_quality_tool_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.by_tool)
      ; Schema.field "byKeeper"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null tool_quality_rate_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.by_keeper)
      ; Schema.field "byRuntime"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null tool_quality_rate_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.by_runtime)
      ; Schema.field "failureCategories"
          ~typ:
            (Schema.non_null
               (Schema.list
                  (Schema.non_null tool_quality_failure_category_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) ->
            q.failure_categories)
      ]

(* Aggregating a 24 hour window took 30 seconds on the REST route, so the
   result of a read is kept for as long as that route kept it. The key is the
   sampling alone: the tool-call ledger is one file set, not one per
   workspace. A client chooses the window, so the number of kept samplings is
   bounded and the oldest is dropped first. *)
let tool_quality_cache_ttl_s = 30.0
let tool_quality_cache_max_entries = 16

type tool_quality_cache_entry = {
  tq_cached_at : float;
  tq_summary : Tool_quality.Summary.t;
}

let tool_quality_cache : tool_quality_cache_entry StringMap.t Atomic.t =
  Atomic.make StringMap.empty

let tool_quality_cache_key = function
  | Tool_quality.Window_hours hours -> Printf.sprintf "window_hours:%h" hours
  | Tool_quality.Recent_n count -> Printf.sprintf "recent_n:%d" count

let is_tool_quality_entry_live ~now (entry : tool_quality_cache_entry) =
  now >= entry.tq_cached_at
  && now -. entry.tq_cached_at <= tool_quality_cache_ttl_s

let rec trim_tool_quality_cache ~keep entries =
  if StringMap.cardinal entries <= tool_quality_cache_max_entries then entries
  else
    let oldest =
      StringMap.fold
        (fun key (entry : tool_quality_cache_entry) best ->
          if String.equal key keep then best
          else
            match best with
            | Some (_, best_at)
              when Float.compare best_at entry.tq_cached_at <= 0 -> best
            | Some _ | None -> Some (key, entry.tq_cached_at))
        entries None
    in
    match oldest with
    | None -> entries
    | Some (key, _) -> trim_tool_quality_cache ~keep (StringMap.remove key entries)

(* [now] is the clock after the read finished, so an entry lives the whole TTL
   even when the read took as long as the TTL. Only expired entries are
   swept: an entry another reader stored after [now] is newer and stays, and a
   slower reader never overwrites a newer entry of its own key. *)
let rec store_tool_quality ~now ~key summary =
  let cur = Atomic.get tool_quality_cache in
  let live =
    StringMap.filter
      (fun _ (e : tool_quality_cache_entry) ->
        now -. e.tq_cached_at <= tool_quality_cache_ttl_s)
      cur
  in
  let kept =
    match StringMap.find_opt key live with
    | Some (existing : tool_quality_cache_entry)
      when Float.compare existing.tq_cached_at now > 0 ->
        live
    | Some _ | None ->
        StringMap.add key { tq_cached_at = now; tq_summary = summary } live
  in
  let next = trim_tool_quality_cache ~keep:key kept in
  if not (Atomic.compare_and_set tool_quality_cache cur next) then
    store_tool_quality ~now ~key summary

let read_tool_quality sampling =
  let key = tool_quality_cache_key sampling in
  let now = Time_compat.now () in
  match StringMap.find_opt key (Atomic.get tool_quality_cache) with
  | Some entry when is_tool_quality_entry_live ~now entry ->
      Ok entry.tq_summary
  | Some _ | None -> (
      match
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
            Tool_quality.aggregate_summary sampling)
      with
      | Ok summary ->
          store_tool_quality ~now:(Time_compat.now ()) ~key summary;
          Ok summary
      | Error (Keeper_tool_call_log.Index_unavailable detail) ->
          Error
            (Gql_field_error.Failed ("tool call ledger unavailable: " ^ detail)))

let patchbay_read_access_of_live (live : live_ctx) : Lane_addon_sources.access =
  let caller = live.caller in
  match (caller.Auth_gate.role, caller.Auth_gate.pat_binding) with
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat ->
      if Result.is_ok (Auth_gate.holds caller Masc_domain.CanAdmin) then
        Lane_addon_sources.Operator_configuration
      else
        Lane_addon_sources.Keeper
          (Auth_gate.actor_of_principal caller.Auth_gate.principal)
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat _
  | ( Masc_domain.Worker,
      (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat _) ) ->
      Lane_addon_sources.Keeper
        (Auth_gate.actor_of_principal caller.Auth_gate.principal)
  | ( Masc_domain.Player,
      (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat _) ) ->
      Lane_addon_sources.Unauthenticated

let patchbay_caller_of_live (live : live_ctx) : Patchbay_toml.caller =
  match Auth_gate.holds live.caller Masc_domain.CanAdmin with
  | Ok _ -> Patchbay_toml.Operator
  | Error _ ->
      Patchbay_toml.Keeper
        (Auth_gate.actor_of_principal live.caller.Auth_gate.principal)

let patchbay_query_fields, patchbay_mutation_fields =
  Graphql_patchbay.make_fields
    ~authorize_read:(fun ctx ->
      Result.map
        (fun live -> (live.workspace_config, patchbay_read_access_of_live live))
        (authorize_entry ctx ~parent:"Query" ~field:"patchbay"))
    ~authorize_patch_write:(fun ctx ->
      Result.map
        (fun live ->
          ( live.workspace_config,
            patchbay_caller_of_live live,
            patchbay_read_access_of_live live ))
        (authorize_entry ctx ~parent:"Mutation" ~field:"savePatch"))
    ~authorize_patch_delete:(fun ctx ->
      Result.map
        (fun live -> (live.workspace_config, patchbay_caller_of_live live))
        (authorize_entry ctx ~parent:"Mutation" ~field:"deletePatch"))
    ~authorize_group_write:(fun ctx ->
      Result.map
        (fun live -> live.workspace_config)
        (authorize_entry ctx ~parent:"Mutation" ~field:"saveKeeperGroup"))
    ~authorize_group_delete:(fun ctx ->
      Result.map
        (fun live -> live.workspace_config)
        (authorize_entry ctx ~parent:"Mutation" ~field:"deleteKeeperGroup"))
    ~authorize_check_harness_upload:(fun ctx ->
      Result.map
        (fun live -> live.workspace_config)
        (authorize_entry ctx ~parent:"Mutation" ~field:"uploadCheckHarness"))
    ~authorize_check_run_cancel:(fun ctx ->
      Result.map
        (fun live -> live.workspace_config)
        (authorize_entry ctx ~parent:"Mutation" ~field:"cancelCheckRun"))
    ~authorize_keeper_group_assign:(fun ctx ->
      Result.map
        (fun live -> live.workspace_config)
        (authorize_entry ctx ~parent:"Mutation" ~field:"setKeeperGroup"))
    ~authorize_cover_generate:(fun ctx ->
      Result.map
        (fun live -> live.workspace_config)
        (authorize_entry ctx ~parent:"Mutation" ~field:"generateLaneCover"))
    ~authorize_dock:(fun ctx ->
      Result.map
        (fun live ->
          ( live.workspace_config,
            patchbay_read_access_of_live live,
            patchbay_caller_of_live live,
            Keeper_access.Caller live.caller ))
        (authorize_entry ctx ~parent:"Query" ~field:"patchbayDock"))
    ~authorize_dock_targets:(fun ctx ->
      Result.map
        (fun live ->
          ( live.workspace_config,
            patchbay_read_access_of_live live,
            patchbay_caller_of_live live ))
        (authorize_entry ctx ~parent:"Query" ~field:"patchbayDockTargets"))
    ~authorize_draft:(fun ctx ->
      Result.map
        (fun live -> (live.workspace_config, patchbay_read_access_of_live live))
        (authorize_entry ctx ~parent:"Query" ~field:"patchbayDraft"))
    ~authorize_reseat:(fun ctx ->
      Result.map
        (fun live -> (live.workspace_config, patchbay_read_access_of_live live))
        (authorize_entry ctx ~parent:"Query" ~field:"patchbayReseat"))
    ~authorize_cable_passages:(fun ctx ->
      Result.map
        (fun live -> (live.workspace_config, patchbay_read_access_of_live live))
        (authorize_entry ctx ~parent:"Query" ~field:"patchbayCablePassages"))

(* Each asked name is judged by the caller's per-Keeper read right, as
   [visible_keeper_tool_approval_modes] judges its rows. The judge runs on the
   request fiber; only the store read goes to the I/O pool. *)
let keeper_identity_connections_field =
  Graphql_keeper_identity_connections.make_field
    ~read:(fun ctx ~keepers ->
      match
        authorize_entry ctx ~parent:"Query" ~field:"keeperIdentityConnections"
      with
      | Error msg -> Error msg
      | Ok live ->
          (match live.reads_keeper with
           | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
           | Some reads_keeper ->
               (* The judge comes first, as in [read_readable_keeper]: a name
                  the caller may not read gets no row and no word about its
                  shape. A readable name becomes a path segment of the store,
                  so it has to be a Keeper name. *)
               let readable = List.filter reads_keeper keepers in
               (match
                  List.find_opt
                    (fun keeper -> not (Keeper_config.validate_name keeper))
                    readable
                with
                | Some invalid ->
                    Error
                      (Gql_field_error.Failed
                         (Keeper_config.invalid_name_error invalid))
                | None ->
                    let base_path = live.workspace_config.base_path in
                    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                      (fun () ->
                        Graphql_keeper_identity_connections.read ~base_path
                          ~keepers:readable
                        |> Result.map_error Gql_field_error.failed))))

(* Each row is judged by the caller's per-Keeper read right, as
   [keeper_identity_connections_field] judges its names. The file read hops to
   a system thread inside [Lane_addon_subscription.configured]; the judge runs
   on the request fiber. *)
let keeper_addon_subscriptions_field =
  Graphql_keeper_addon_subscriptions.make_field ~read:(fun ctx ->
    match authorize_entry ctx ~parent:"Query" ~field:"keeperAddonSubscriptions" with
    | Error msg -> Error msg
    | Ok live ->
        (match live.reads_keeper with
         | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
         | Some reads_keeper ->
             Graphql_keeper_addon_subscriptions.read
               ~config:live.workspace_config ~reads_keeper
             |> Result.map_error Gql_field_error.failed))

let dashboard_shell_field =
  Graphql_dashboard_shell.make_field ~authorize:(fun ctx ->
    match authorize_entry ctx ~parent:"Query" ~field:"dashboardShell" with
    | Error msg -> Error msg
    | Ok live -> Ok live.workspace_config)

let host_disk_field =
  Graphql_dashboard_shell.make_host_disk_field ~authorize:(fun ctx ->
    match authorize_entry ctx ~parent:"Query" ~field:"hostDisk" with
    | Error msg -> Error msg
    | Ok live -> Ok live.workspace_config)

let shared_storage_field =
  Graphql_shared_storage.make_field ~read:(fun ctx ->
    match authorize_entry ctx ~parent:"Query" ~field:"sharedStorage" with
    | Error msg -> Error msg
    | Ok live ->
        let reads_keeper = Option.value live.reads_keeper ~default:(Fun.const false) in
        let base_path = live.workspace_config.base_path in
        Keeper_storage.inspect ~base_path ~reads_keeper
        |> Result.map (fun folders -> base_path, folders)
        |> Result.map_error (fun e ->
               Gql_field_error.Failed (Keeper_storage.error_message e)))

let storage_candidate_fields, storage_mutation_fields =
  Graphql_shared_storage.make_grant_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_shared_storage.config = live.workspace_config
          ; reads_keeper = live.reads_keeper
          ; actor = Auth_gate.actor_of_principal live.caller.Auth_gate.principal
          })

let web_push_query_fields, web_push_mutation_fields =
  Graphql_web_push.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_web_push.dir =
              Filename.concat (Workspace.masc_dir live.workspace_config)
                Web_push_file.dir_name
          ; caller = live.caller.Auth_gate.principal
          })

let board_query_fields =
  Graphql_board.make_fields ~authorize:(fun ctx ~field ->
    match authorize_entry ctx ~parent:"Query" ~field with
    | Error msg -> Error msg
    | Ok live ->
        if not (Auth_gate.is_human_member live.caller) then
          Error
            (Gql_field_error.Forbidden
               "member access requires an active workspace member")
        else
          match live.board_reader with
          | None -> Error (Gql_field_error.Failed "Board reader is not configured")
          | Some reader ->
              Ok
                { Graphql_board.base_path = live.workspace_config.base_path
                ; reader
                ; actor =
                    Some
                      (Auth_gate.actor_of_principal
                         live.caller.Auth_gate.principal)
                })

let gate_query_fields =
  Graphql_gate.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_gate.config = live.workspace_config
          ; reads_keeper = live.reads_keeper
          })
let published_artifacts_query_fields =
  Graphql_published_artifacts.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_published_artifacts.config = live.workspace_config
          ; caller = live.caller
          })

let dashboard_gate_fields =
  Graphql_dashboard_gate.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live -> Ok { Graphql_dashboard_gate.config = live.workspace_config })

let keepers_query_fields =
  Graphql_keepers.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_keepers.config = live.workspace_config
          ; caller = live.caller
          ; reads_keeper = live.reads_keeper
          ; authz_state = live.authz_state
          ; observer_instance_id = live.observer_instance_id
          })

let sandboxes_query_fields =
  Graphql_sandboxes.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_sandboxes.fleet = live.sandbox_request
          ; caller = live.caller
          ; authz_state = live.authz_state
          })

let candle_query_fields =
  Graphql_candle.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live -> Ok live.candle_request)

let runtime_tools_usage_query_fields =
  Graphql_runtime_tools_usage.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_runtime_tools_usage.request = Lazy.force live.runtime_tools_usage_request
          ; caller = live.caller
          ; authz_state = live.authz_state
          })


let logs_and_keeper_memory_query_fields =
  Graphql_logs_and_keeper_memory.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_logs_and_keeper_memory.config = live.workspace_config
          ; caller = live.caller
          ; reads_keeper = live.reads_keeper
          ; authz_state = live.authz_state
          })

let ops_core_query_fields =
  Graphql_ops_core.make_fields
    ~authorize:(fun ctx ~parent ~field ->
      match authorize_entry ctx ~parent ~field with
      | Error msg -> Error msg
      | Ok live ->
          Ok
            { Graphql_ops_core.config = live.workspace_config
            ; operator_id =
                Auth_gate.actor_of_principal live.caller.Auth_gate.principal
            ; reads_keeper = live.reads_keeper
            })
    ~goal_typ ~task_typ ~goal_store_unavailable_typ

let lane_addons_query_fields =
  Graphql_lane_addons.make_fields ~authorize:(fun ctx ~parent ~field ->
    match authorize_entry ctx ~parent ~field with
    | Error msg -> Error msg
    | Ok live ->
        Ok
          { Graphql_lane_addons.request = live.lane_addons_request
          ; caller = live.caller
          ; access = patchbay_read_access_of_live live
          })

let with_lane_cover_generator_for_test ~is_available ~generate f =
  Graphql_patchbay.with_lane_cover_generator_for_test
    { is_available; generate } f

(* ------------------------------------------------------------------------- *)
(* Wiki log                                                                   *)
(*                                                                           *)
(* The newest lines of the wiki's log.md. The route [GET /api/v1/wiki/log]    *)
(* reads the same Wiki_log_page, so the two answers cannot drift apart.      *)
(* ------------------------------------------------------------------------- *)

let wiki_log_entry_typ =
  Schema.obj "WikiLogEntry"
    ~fields:
      [ Schema.field "idx"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.idx)
      ; Schema.field "writtenAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.written_at)
      ; Schema.field "action"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.action)
      ; Schema.field "revision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.revision)
      ; Schema.field "page"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.page)
      ; Schema.field "author"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.author)
      ; Schema.field "note"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.note)
      ]

let wiki_log_typ =
  Schema.obj "WikiLog"
    ~fields:
      [ Schema.field "totalLines"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_log_page.t) -> l.total_lines)
      ; Schema.field "unknownAction"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_log_page.t) -> l.unknown_action)
      ; Schema.field "unreadableLine"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_log_page.t) -> l.unreadable_line)
      ; Schema.field "limit"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_log_page.t) -> l.limit)
      ; Schema.field "entries"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null wiki_log_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_log_page.t) -> l.entries)
      ]

(* ------------------------------------------------------------------------- *)
(* Wiki search                                                                *)
(*                                                                           *)
(* The pages that match a query, best first. The route                       *)
(* [GET /api/v1/wiki/search] answers from the same Wiki_search, so the two   *)
(* cannot rank or cut one query differently.                                 *)
(* ------------------------------------------------------------------------- *)

type wiki_source = Wiki_page.wiki_source =
  | Direct_experience
  | Research
  | Experiment
  | Observation
[@@deriving enumerate]

let wiki_source_name = function
  | Direct_experience -> "DIRECT_EXPERIENCE"
  | Research -> "RESEARCH"
  | Experiment -> "EXPERIMENT"
  | Observation -> "OBSERVATION"

let wiki_source_enum_values =
  List.map
    (fun v -> Schema.enum_value (wiki_source_name v) ~value:v)
    all_of_wiki_source

let wiki_source_typ = Schema.enum "WikiSource" ~values:wiki_source_enum_values
let wiki_source_arg_typ = Arg.enum "WikiSource" ~values:wiki_source_enum_values

let wiki_search_tier_name = function
  | Wiki_search.Whole_query -> "WHOLE_QUERY"
  | Wiki_search.Every_term -> "EVERY_TERM"

let wiki_search_tier_typ =
  Schema.enum "WikiSearchTier"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (wiki_search_tier_name v) ~value:v)
         Wiki_search.all_of_tier)

let wiki_search_snippet_typ =
  Schema.obj "WikiSearchSnippet"
    ~fields:
      [ Schema.field "line"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Wiki_search.snippet) -> s.line)
      ; Schema.field "text"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Wiki_search.snippet) -> s.text)
      ]

(* The wiki lint: what [GET /api/v1/wiki/lint] answers, read from the same
   [Wiki_lint_page.read]. [counts] has one row per kind, zero included;
   the duplicate-title count is the length of [duplicateTitleCandidates]. *)
let wiki_lint_kind_name = function
  | Wiki_lint.Broken_link_kind -> "BROKEN_LINK"
  | Wiki_lint.Unsupported_link_kind -> "UNSUPPORTED_LINK"
  | Wiki_lint.Broken_media_embed_kind -> "BROKEN_MEDIA_EMBED"
  | Wiki_lint.Broken_wiki_embed_kind -> "BROKEN_WIKI_EMBED"
  | Wiki_lint.Broken_artifact_embed_kind -> "BROKEN_ARTIFACT_EMBED"
  | Wiki_lint.Invalid_embed_kind -> "INVALID_EMBED"
  | Wiki_lint.Unsupported_embed_kind -> "UNSUPPORTED_EMBED"
  | Wiki_lint.Orphan_kind -> "ORPHAN"
  | Wiki_lint.Orphan_unconfirmed_kind -> "ORPHAN_UNCONFIRMED"
  | Wiki_lint.Missing_sources_kind -> "MISSING_SOURCES"
  | Wiki_lint.Hearsay_only_kind -> "HEARSAY_ONLY"
  | Wiki_lint.Unreadable_page_kind -> "UNREADABLE_PAGE"
  | Wiki_lint.Revision_log_gap_kind -> "REVISION_LOG_GAP"
  | Wiki_lint.Revision_log_hole_kind -> "REVISION_LOG_HOLE"

let wiki_lint_kind_typ =
  Schema.enum "WikiLintKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (wiki_lint_kind_name v) ~value:v)
         Wiki_lint.all_kinds)

let wiki_lint_count_typ =
  Schema.obj "WikiLintCount"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null wiki_lint_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ ((kind : Wiki_lint.kind), (_ : int)) -> kind)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_ : Wiki_lint.kind), count) -> count)
      ]

let wiki_lint_finding_typ =
  Schema.obj "WikiLintFinding"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null wiki_lint_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.kind)
      ; Schema.field "subject"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.subject)
      ; Schema.field "page"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.page)
      ; Schema.field "file"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.file)
      ; Schema.field "line"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.line)
      ; Schema.field "target"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.target)
      ; Schema.field "form"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.form)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.reason)
      ; Schema.field "logRevision"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.log_revision)
      ; Schema.field "pageRevision"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.page_revision)
      ; Schema.field "missingRevision"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (f : Wiki_lint_page.finding_view) ->
            f.missing_revision)
      ]

let wiki_duplicate_title_candidate_typ =
  Schema.obj "WikiDuplicateTitleCandidate"
    ~fields:
      [ Schema.field "pageA"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
            c.page_a)
      ; Schema.field "titleA"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
            c.title_a)
      ; Schema.field "pageB"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
            c.page_b)
      ; Schema.field "titleB"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
            c.title_b)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
            c.reason)
      ]

let wiki_lint_typ =
  Schema.obj "WikiLint"
    ~fields:
      [ Schema.field "totalFindings"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) -> List.length l.findings)
      ; Schema.field "orphans"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) ->
            Wiki_lint_page.orphans_of_findings l.findings)
      ; Schema.field "pagesTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.pages_total)
      ; Schema.field "pagesUnreadable"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.pages_unreadable)
      ; Schema.field "logHoleSuppressed"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.log_hole_suppressed)
      ; Schema.field "logUnknownAction"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.log_unknown_action)
      ; Schema.field "logUnreadableLine"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.log_unreadable_line)
      ; Schema.field "counts"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null wiki_lint_count_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.counts)
      ; Schema.field "duplicateTitleCandidates"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null wiki_duplicate_title_candidate_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) ->
            l.duplicate_title_candidates)
      ; Schema.field "findings"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null wiki_lint_finding_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_lint_page.t) ->
            List.map Wiki_lint_page.finding_view l.findings)
      ]

(* The wiki index reads through [Wiki_index_page.read]. Canonical page nodes,
   their detail, keyset pages and facets all project that one analysis. *)
let wiki_unreadable_page_typ =
  Schema.obj "WikiUnreadablePage"
    ~fields:
      [ Schema.field "file"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Wiki_pages.unreadable_page) -> u.file)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Wiki_pages.unreadable_page) -> u.reason)
      ]

(* ------------------------------------------------------------------------- *)
(* One wiki page: what [GET /api/v1/wiki/:slug] answers, read from the same  *)
(* Wiki_detail_page. The link and embed kinds are enums; the value a kind    *)
(* carries sits in a nullable field beside it.                               *)
(* ------------------------------------------------------------------------- *)

type wiki_link_kind =
  | Wiki_link_page
  | Wiki_link_own_file
  | Wiki_link_external
  | Wiki_link_invalid_name
  | Wiki_link_unsupported
[@@deriving enumerate]

let wiki_link_kind = function
  | Wiki_detail_page.Link_page -> Wiki_link_page
  | Wiki_detail_page.Link_own_file -> Wiki_link_own_file
  | Wiki_detail_page.Link_external -> Wiki_link_external
  | Wiki_detail_page.Link_invalid_name -> Wiki_link_invalid_name
  | Wiki_detail_page.Link_unsupported _ -> Wiki_link_unsupported

let wiki_link_kind_name = function
  | Wiki_link_page -> "PAGE"
  | Wiki_link_own_file -> "OWN_FILE"
  | Wiki_link_external -> "EXTERNAL"
  | Wiki_link_invalid_name -> "INVALID_NAME"
  | Wiki_link_unsupported -> "UNSUPPORTED"

let wiki_link_kind_typ =
  Schema.enum "WikiLinkKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (wiki_link_kind_name v) ~value:v)
         all_of_wiki_link_kind)

type wiki_embed_kind =
  | Wiki_embed_media
  | Wiki_embed_wiki
  | Wiki_embed_artifact
  | Wiki_embed_invalid
  | Wiki_embed_unsupported
[@@deriving enumerate]

let wiki_embed_kind = function
  | Wiki_detail_page.Embed_media _ -> Wiki_embed_media
  | Wiki_detail_page.Embed_wiki -> Wiki_embed_wiki
  | Wiki_detail_page.Embed_artifact -> Wiki_embed_artifact
  | Wiki_detail_page.Embed_invalid _ -> Wiki_embed_invalid
  | Wiki_detail_page.Embed_unsupported _ -> Wiki_embed_unsupported

let wiki_embed_kind_name = function
  | Wiki_embed_media -> "MEDIA"
  | Wiki_embed_wiki -> "WIKI"
  | Wiki_embed_artifact -> "ARTIFACT"
  | Wiki_embed_invalid -> "INVALID"
  | Wiki_embed_unsupported -> "UNSUPPORTED"

let wiki_embed_kind_typ =
  Schema.enum "WikiEmbedKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (wiki_embed_kind_name v) ~value:v)
         all_of_wiki_embed_kind)

type wiki_embed_syntax = Wiki_link.embed_syntax =
  | Obsidian_embed
  | Markdown_media
[@@deriving enumerate]

let wiki_embed_syntax_name = function
  | Obsidian_embed -> "OBSIDIAN"
  | Markdown_media -> "MARKDOWN_MEDIA"

let wiki_embed_syntax_typ =
  Schema.enum "WikiEmbedSyntax"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (wiki_embed_syntax_name v) ~value:v)
         all_of_wiki_embed_syntax)

let wiki_outgoing_link_typ =
  Schema.obj "WikiOutgoingLink"
    ~fields:
      [ Schema.field "text"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.text)
      ; Schema.field "kind"
          ~typ:(Schema.non_null wiki_link_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> wiki_link_kind l.kind)
      ; Schema.field "target"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.target)
      ; Schema.field "raw"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.raw)
      ; Schema.field "line"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.line)
      ; Schema.field "exists"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.exists)
      ; Schema.field "shape"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (l : Wiki_detail_page.link_view) ->
            match l.kind with
            | Wiki_detail_page.Link_unsupported shape -> Some shape
            | Wiki_detail_page.Link_page
            | Wiki_detail_page.Link_own_file
            | Wiki_detail_page.Link_external
            | Wiki_detail_page.Link_invalid_name -> None)
      ]

let wiki_embed_typ =
  Schema.obj "WikiEmbed"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null wiki_embed_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> wiki_embed_kind e.kind)
      ; Schema.field "target"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.target)
      ; Schema.field "label"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.label)
      ; Schema.field "syntax"
          ~typ:(Schema.non_null wiki_embed_syntax_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.syntax)
      ; Schema.field "raw"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.raw)
      ; Schema.field "exists"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.exists)
      ; Schema.field "path"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (e : Wiki_detail_page.embed_view) ->
            match e.kind with
            | Wiki_detail_page.Embed_media { path } -> path
            | Wiki_detail_page.Embed_wiki
            | Wiki_detail_page.Embed_artifact
            | Wiki_detail_page.Embed_invalid _
            | Wiki_detail_page.Embed_unsupported _ -> None)
      ]

type wiki_page_value =
  | Wiki_page_summary of Wiki_index_page.page_row
  | Wiki_page_detail of Wiki_detail_page.t

type wiki_page_view =
  { wiki_base_path : string
  ; wiki_value : wiki_page_value
  }

let wiki_page_project ~summary ~detail view =
  match view.wiki_value with
  | Wiki_page_summary row -> summary row
  | Wiki_page_detail page -> detail page

let wiki_page_row_map ~base_path rows =
  List.fold_left
    (fun acc (row : Wiki_index_page.page_row) ->
       StringMap.add row.slug
         { wiki_base_path = base_path; wiki_value = Wiki_page_summary row }
         acc)
    StringMap.empty rows

let wiki_page_slug view =
  wiki_page_project view
    ~summary:(fun (row : Wiki_index_page.page_row) -> row.slug)
    ~detail:(fun (page : Wiki_detail_page.t) -> page.slug)

let wiki_page_error = function
  | Wiki_detail_page.Unavailable detail ->
    Gql_field_error.Failed ("wiki page unavailable: " ^ detail)
  | ( Wiki_detail_page.Invalid_slug _
    | Wiki_detail_page.Not_found _
    | Wiki_detail_page.Unreadable _ ) as refused ->
    Gql_field_error.Failed (Wiki_detail_page.error_message refused)

let wiki_page_detail_typ =
  Schema.obj "WikiPageDetail"
    ~fields:
      [ Schema.field "bodyMarkdown"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Wiki_detail_page.t) -> p.body)
      ; Schema.field "outgoingLinks"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null wiki_outgoing_link_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Wiki_detail_page.t) -> p.outgoing_links)
      ; Schema.field "embeds"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null wiki_embed_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Wiki_detail_page.t) -> p.embeds)
      ; Schema.field "backlinks"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Wiki_detail_page.t) -> p.backlinks)
      ; Schema.field "lintFindings"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null wiki_lint_finding_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Wiki_detail_page.t) ->
            List.map Wiki_lint_page.finding_view p.findings)
      ]

let wiki_page_typ =
  Schema.obj "WikiPage"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ view -> encode_global_id Wiki_page_node (wiki_page_slug view))
      ; Schema.field "slug"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ view -> wiki_page_slug view)
      ; Schema.field "file"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.file)
              ~detail:(fun (page : Wiki_detail_page.t) -> page.file))
      ; Schema.field "title"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.title)
              ~detail:(fun (page : Wiki_detail_page.t) -> (page.fm.title :> string)))
      ; Schema.field "summary"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.summary)
              ~detail:(fun (page : Wiki_detail_page.t) -> (page.fm.summary :> string)))
      ; Schema.field "source"
          ~typ:(Schema.non_null wiki_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.source)
              ~detail:(fun (page : Wiki_detail_page.t) -> page.fm.source))
      ; Schema.field "author"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.author)
              ~detail:(fun (page : Wiki_detail_page.t) -> (page.fm.author :> string)))
      ; Schema.field "created"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.created)
              ~detail:(fun (page : Wiki_detail_page.t) -> (page.fm.created :> string)))
      ; Schema.field "updated"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.updated)
              ~detail:(fun (page : Wiki_detail_page.t) -> page.updated))
      ; Schema.field "revision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.revision)
              ~detail:(fun (page : Wiki_detail_page.t) -> page.fm.revision))
      ; Schema.field "tags"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.tags)
              ~detail:(fun (page : Wiki_detail_page.t) ->
                List.map (fun (tag : Wiki_page.Tag.t) -> (tag :> string)) page.fm.tags))
      ; Schema.field "backlinkCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.backlink_count)
              ~detail:(fun (page : Wiki_detail_page.t) -> List.length page.backlinks))
      ; Schema.field "outgoingLinkCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.outgoing_link_count)
              ~detail:(fun (page : Wiki_detail_page.t) -> List.length page.outgoing_links))
      ; Schema.field "sourcesCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.sources_count)
              ~detail:(fun (page : Wiki_detail_page.t) -> page.sources.references))
      ; Schema.field "hearsayCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.hearsay_count)
              ~detail:(fun (page : Wiki_detail_page.t) -> page.sources.hearsay))
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            wiki_page_project view
              ~summary:(fun (row : Wiki_index_page.page_row) -> row.sha256)
              ~detail:(fun (page : Wiki_detail_page.t) -> page.sha256))
      ; Schema.io_field "detail"
          ~typ:(Schema.non_null wiki_page_detail_typ)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            match view.wiki_value with
            | Wiki_page_detail page -> Ok page
            | Wiki_page_summary row ->
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                Wiki_detail_page.read ~base_path:view.wiki_base_path ~slug:row.slug
                |> Result.map_error wiki_page_error))
      ]

let wiki_page_as_node = Schema.add_type node_typ wiki_page_typ
let wiki_page_connection_typ = make_connection_typ ~prefix:"WikiPage" wiki_page_typ

let wiki_cursor_slug raw =
  match Wiki_page_name.validate_page_name raw with
  | Ok _ -> Ok raw
  | Error _ -> Error "Invalid Wiki cursor slug"

let wiki_text_cursor_codec ~prefix ~descending :
    (string * string) Graphql_relay_connection.key_codec =
  {
    prefix;
    encode_key =
      (fun (primary, slug) -> Base64.encode_string primary ^ ":" ^ slug);
    decode_key =
      (fun raw ->
        match String.index_opt raw ':' with
        | None -> Error "Missing Wiki cursor separator"
        | Some sep ->
          let encoded = String.sub raw 0 sep in
          let slug = String.sub raw (sep + 1) (String.length raw - sep - 1) in
          (match Base64.decode encoded with
           | Error _ -> Error "Invalid Wiki cursor primary key"
           | Ok primary -> Result.map (fun slug -> primary, slug) (wiki_cursor_slug slug)));
    equal_key =
      (fun (primary_a, slug_a) (primary_b, slug_b) ->
        String.equal primary_a primary_b && String.equal slug_a slug_b);
    compare_key =
      (fun (primary_a, slug_a) (primary_b, slug_b) ->
        let c =
          if descending then String.compare primary_b primary_a
          else String.compare primary_a primary_b
        in
        if c <> 0 then c else String.compare slug_a slug_b);
  }

let wiki_rank_cursor_codec : (int * string) Graphql_relay_connection.key_codec =
  {
    prefix = "WikiPageRank";
    encode_key = (fun (rank, slug) -> string_of_int rank ^ ":" ^ slug);
    decode_key =
      (fun raw ->
        match String.index_opt raw ':' with
        | None -> Error "Missing Wiki rank cursor separator"
        | Some sep ->
          let raw_rank = String.sub raw 0 sep in
          let slug = String.sub raw (sep + 1) (String.length raw - sep - 1) in
          (match int_of_string_opt raw_rank with
           | Some rank when rank >= 0 && String.equal (string_of_int rank) raw_rank ->
             Result.map (fun slug -> rank, slug) (wiki_cursor_slug slug)
           | Some _ | None -> Error "Invalid Wiki rank cursor key"));
    equal_key =
      (fun (rank_a, slug_a) (rank_b, slug_b) ->
        Int.equal rank_a rank_b && String.equal slug_a slug_b);
    compare_key =
      (fun (rank_a, slug_a) (rank_b, slug_b) ->
        let c = Int.compare rank_b rank_a in
        if c <> 0 then c else String.compare slug_a slug_b);
  }

type wiki_page_sort =
  | Wiki_sort_title
  | Wiki_sort_updated
  | Wiki_sort_rank
[@@deriving enumerate]

let wiki_page_sort_name = function
  | Wiki_sort_title -> "TITLE"
  | Wiki_sort_updated -> "UPDATED"
  | Wiki_sort_rank -> "RANK"

let wiki_page_sort_arg_typ =
  Arg.enum "WikiPageSort"
    ~values:
      (List.map
         (fun value -> Schema.enum_value (wiki_page_sort_name value) ~value)
         all_of_wiki_page_sort)

let wiki_page_sort_domain = function
  | Wiki_sort_title -> Wiki_index_page.Sort_title
  | Wiki_sort_updated -> Wiki_index_page.Sort_updated
  | Wiki_sort_rank -> Wiki_index_page.Sort_rank

let slice_wiki_page_connection ~base_path ~sort ?first ?after ?last ?before rows =
  let connection =
    match sort with
    | Wiki_index_page.Sort_title ->
      Graphql_relay_connection.slice_by_key
        ~codec:(wiki_text_cursor_codec ~prefix:"WikiPageTitle" ~descending:false)
        ~key_of:(fun (row : Wiki_index_page.page_row) ->
          String.lowercase_ascii row.title, row.slug)
        ?first ?after ?last ?before rows
    | Wiki_index_page.Sort_updated ->
      Graphql_relay_connection.slice_by_key
        ~codec:(wiki_text_cursor_codec ~prefix:"WikiPageUpdated" ~descending:true)
        ~key_of:(fun (row : Wiki_index_page.page_row) -> row.updated, row.slug)
        ?first ?after ?last ?before rows
    | Wiki_index_page.Sort_rank ->
      Graphql_relay_connection.slice_by_key ~codec:wiki_rank_cursor_codec
        ~key_of:(fun (row : Wiki_index_page.page_row) -> row.backlink_count, row.slug)
        ?first ?after ?last ?before rows
  in
  connection
  |> Result.map
       (map_connection_nodes (fun row ->
          { wiki_base_path = base_path; wiki_value = Wiki_page_summary row }))
  |> Result.map_error Gql_field_error.failed

type wiki_index_view =
  { wiki_index_base : string
  ; wiki_index : Wiki_index_page.t
  }

type wiki_source_facet_view =
  { facet_source : Wiki_page.wiki_source
  ; facet_count : int
  }

let wiki_tag_count_typ =
  Schema.obj "WikiTagCount"
    ~fields:
      [ Schema.field "tag"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((tag, _count) : string * int) -> tag)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_tag, count) : string * int) -> count)
      ]

let wiki_source_count_typ =
  Schema.obj "WikiSourceCount"
    ~fields:
      [ Schema.field "source"
          ~typ:(Schema.non_null wiki_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (facet : wiki_source_facet_view) -> facet.facet_source)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (facet : wiki_source_facet_view) -> facet.facet_count)
      ]

let wiki_index_typ =
  Schema.obj "WikiIndex"
    ~fields:
      [ Schema.field "pagesTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (view : wiki_index_view) -> view.wiki_index.pages_total)
      ; Schema.field "pagesReadable"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.wiki_index.pages_readable)
      ; Schema.field "pagesUnreadable"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.wiki_index.pages_unreadable)
      ; Schema.io_field "pages"
          ~typ:(Schema.non_null wiki_page_connection_typ)
          ~args:
            Arg.
              [ Arg.arg "first" ~typ:Arg.int
              ; Arg.arg "after" ~typ:Arg.string
              ; Arg.arg "last" ~typ:Arg.int
              ; Arg.arg "before" ~typ:Arg.string
              ; Arg.arg "tag" ~typ:Arg.string
              ; Arg.arg "source" ~typ:wiki_source_arg_typ
              ; Arg.arg "sort" ~typ:wiki_page_sort_arg_typ
              ]
          ~resolve:(fun _ view first after last before tag source sort ->
            let sort =
              match sort with
              | Some value -> wiki_page_sort_domain value
              | None -> Wiki_index_page.Sort_title
            in
            let rows =
              Wiki_index_page.select_pages ?tag ?source ~sort view.wiki_index.pages
            in
            slice_wiki_page_connection ~base_path:view.wiki_index_base ~sort
              ?first ?after ?last ?before rows)
      ; Schema.field "tags"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null wiki_tag_count_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.wiki_index.tags)
      ; Schema.field "sources"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null wiki_source_count_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            List.filter_map
              (fun (raw, count) ->
                 match Wiki_page.source_of_string_opt raw with
                 | Some facet_source -> Some { facet_source; facet_count = count }
                 | None -> None)
              view.wiki_index.sources)
      ; Schema.field "unreadablePages"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null wiki_unreadable_page_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.wiki_index.unreadable_pages)
      ; Schema.field "lint"
          ~typ:(Schema.non_null wiki_lint_typ)
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.wiki_index.lint)
      ]

type wiki_search_hit_view =
  { search_hit : Wiki_search.hit
  ; search_page : wiki_page_view
  }

type wiki_search_view =
  { search_result : Wiki_search.t
  ; search_hits : wiki_search_hit_view list
  }

let attach_wiki_search_hits ~base_path index found =
  let pages = wiki_page_row_map ~base_path index.Wiki_index_page.pages in
  let rec attach acc = function
    | [] -> Ok (List.rev acc)
    | (hit : Wiki_search.hit) :: rest ->
      (match StringMap.find_opt hit.page.slug pages with
       | Some search_page -> attach ({ search_hit = hit; search_page } :: acc) rest
       | None ->
         Error
           (Gql_field_error.Failed
              (Printf.sprintf
                 "wiki search row %s is missing from its shared index"
                 hit.page.slug)))
  in
  match attach [] found.Wiki_search.hits with
  | Ok search_hits -> Ok { search_result = found; search_hits }
  | Error _ as error -> error

let wiki_search_hit_typ =
  Schema.obj "WikiSearchHit"
    ~fields:
      [ Schema.field "page"
          ~typ:(Schema.non_null wiki_page_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (view : wiki_search_hit_view) -> view.search_page)
      ; Schema.field "score"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.search_hit.score)
      ; Schema.field "matchTier"
          ~typ:(Schema.non_null wiki_search_tier_typ)
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.search_hit.tier)
      ; Schema.field "snippets"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null wiki_search_snippet_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.search_hit.snippets)
      ]

let wiki_search_typ =
  Schema.obj "WikiSearch"
    ~fields:
      [ Schema.field "query"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (view : wiki_search_view) -> view.search_result.query)
      ; Schema.field "limit"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.search_result.limit)
      ; Schema.field "results"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null wiki_search_hit_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ view -> view.search_hits)
      ]

type save_wiki_page_input = {
  input_slug : string;
  input_title : string option;
  input_summary : string option;
  input_source : Wiki_page.wiki_source option;
  input_tags : string list option;
  input_body : string;
  input_note : string option;
  input_expected_sha256 : string option;
  input_expected_revision : int option;
}

let save_wiki_page_input_typ =
  Arg.obj "SaveWikiPageInput"
    ~coerce:(fun slug title summary source tags body note expected_sha256 expected_revision ->
      { input_slug = slug
      ; input_title = title
      ; input_summary = summary
      ; input_source = source
      ; input_tags = tags
      ; input_body = body
      ; input_note = note
      ; input_expected_sha256 = expected_sha256
      ; input_expected_revision = expected_revision
      })
    ~fields:
      Arg.
        [ arg "slug" ~typ:(non_null string)
        ; arg "title" ~typ:string
        ; arg "summary" ~typ:string
        ; arg "source" ~typ:wiki_source_arg_typ
        ; arg "tags" ~typ:(list (non_null string))
        ; arg "body" ~typ:(non_null string)
        ; arg "note" ~typ:string
        ; arg "expectedSha256" ~typ:string
        ; arg "expectedRevision" ~typ:int
        ]

type save_wiki_action =
  | Save_wiki_created
  | Save_wiki_updated

let save_wiki_action_typ =
  Schema.enum "WikiSaveAction"
    ~values:
      [ Schema.enum_value "CREATED" ~value:Save_wiki_created
      ; Schema.enum_value "UPDATED" ~value:Save_wiki_updated
      ]

type save_wiki_validation = {
  field : string option;
  message : string;
}

let save_wiki_page_success_typ =
  Schema.obj "SaveWikiPageSuccess"
    ~fields:
      [ Schema.field "action"
          ~typ:(Schema.non_null save_wiki_action_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (saved, _) ->
            match saved.Wiki_page_save.action with
            | Wiki_page_save.Created -> Save_wiki_created
            | Wiki_page_save.Updated -> Save_wiki_updated)
      ; Schema.field "slug"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.slug)
      ; Schema.field "revision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.revision)
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.sha256)
      ; Schema.field "warnings"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.warnings)
      ; Schema.field "missingMediaRefs"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.missing_media_refs)
      ; Schema.field "page"
          ~typ:wiki_page_typ
          ~args:Arg.[]
          ~resolve:(fun _ (_, page) -> page)
      ]

let save_wiki_page_conflict_typ =
  Schema.obj "SaveWikiPageConflict"
    ~fields:
      [ Schema.field "message"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (conflict, _) -> conflict.Wiki_page_save.message)
      ; Schema.field "page"
          ~typ:wiki_page_typ
          ~args:Arg.[]
          ~resolve:(fun _ (_, page) -> page)
      ]

let save_wiki_page_validation_failure_typ =
  Schema.obj "SaveWikiPageValidationFailure"
    ~fields:
      [ Schema.field "field"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (failure : save_wiki_validation) -> failure.field)
      ; Schema.field "message"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (failure : save_wiki_validation) -> failure.message)
      ]

let save_wiki_page_unavailable_typ =
  Schema.obj "SaveWikiPageUnavailable"
    ~fields:
      [ Schema.field "message"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ message -> message)
      ]

let save_wiki_page_result_typ : (ctx, [ `SaveWikiPageResult ]) Schema.abstract_typ =
  Schema.union "SaveWikiPageResult"

let save_wiki_page_as_success =
  Schema.add_type save_wiki_page_result_typ save_wiki_page_success_typ
let save_wiki_page_as_conflict =
  Schema.add_type save_wiki_page_result_typ save_wiki_page_conflict_typ
let save_wiki_page_as_validation_failure =
  Schema.add_type save_wiki_page_result_typ save_wiki_page_validation_failure_typ
let save_wiki_page_as_unavailable =
  Schema.add_type save_wiki_page_result_typ save_wiki_page_unavailable_typ

let save_wiki_detail_error = function
  | Wiki_detail_page.Invalid_slug message
  | Wiki_detail_page.Not_found message
  | Wiki_detail_page.Unreadable message
  | Wiki_detail_page.Unavailable message -> message

let save_wiki_page_view ~base_path slug =
  match Wiki_detail_page.read ~base_path ~slug with
  | Ok page -> Ok { wiki_base_path = base_path; wiki_value = Wiki_page_detail page }
  | Error error -> Error (save_wiki_detail_error error)

let save_wiki_page_mutation_fields =
  [ Schema.io_field "saveWikiPage"
      ~typ:(Schema.non_null save_wiki_page_result_typ)
      ~args:
        Arg.
          [ Arg.arg "input" ~typ:(Arg.non_null save_wiki_page_input_typ) ]
      ~resolve:(fun info () input ->
        match authorize_entry info.ctx ~parent:"Mutation" ~field:"saveWikiPage" with
        | Error msg -> Error msg
        | Ok live ->
          let config = live.workspace_config in
          let base_path = config.base_path in
          let actor = Auth_gate.actor_of_principal live.caller.Auth_gate.principal in
          let request =
            { Wiki_page_save.expected_sha256 = input.input_expected_sha256
            ; expected_revision = input.input_expected_revision
            ; title = input.input_title
            ; summary = input.input_summary
            ; source = input.input_source
            ; tags = input.input_tags
            ; body = input.input_body
            ; note = input.input_note
            }
          in
          Ok
            (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
               match Wiki_page_save.save ~config ~actor ~slug:input.input_slug request with
               | Wiki_page_save.Saved saved ->
                 (* The write is already on disk when this read runs, so a
                    failed read still answers Success; [page] is null and the
                    client reads the detail itself. Unavailable would tell the
                    editor the save failed, and its retry would conflict with
                    its own write. *)
                 (match save_wiki_page_view ~base_path saved.slug with
                  | Ok page -> save_wiki_page_as_success (saved, Some page)
                  | Error (_ : string) -> save_wiki_page_as_success (saved, None))
               | Wiki_page_save.Conflict_cas conflict ->
                 (match conflict.current_revision with
                  | None -> save_wiki_page_as_conflict (conflict, None)
                  | Some _ ->
                    (match save_wiki_page_view ~base_path input.input_slug with
                     | Ok page -> save_wiki_page_as_conflict (conflict, Some page)
                     | Error message -> save_wiki_page_as_unavailable message))
               | Wiki_page_save.Validation_failed { field; message; _ } ->
                 save_wiki_page_as_validation_failure { field; message }
               | Wiki_page_save.Unavailable message ->
                 save_wiki_page_as_unavailable message)))
  ]

(* ------------------------------------------------------------------------- *)
(* Verification requests                                                      *)
(* ------------------------------------------------------------------------- *)

(* The two questions the request store answers: what waits on an operator, and
   what was ever submitted. The names are the ones the route's [view] takes,
   upper-cased. *)
let verification_requests_view_name = function
  | Verification_requests_page.Ask_awaiting -> "AWAITING"
  | Verification_requests_page.Ask_all -> "ALL"

let verification_requests_view_arg_typ =
  Arg.enum "VerificationRequestsView"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (verification_requests_view_name v) ~value:v)
         Verification_requests_page.all_of_requested_view)

let verification_review_state_name = function
  | Verification_requests_page.Review_unobserved -> "UNOBSERVED"
  | Verification_requests_page.Review_running -> "RUNNING"
  | Verification_requests_page.Review_approved -> "APPROVED"
  | Verification_requests_page.Review_rejected -> "REJECTED"
  | Verification_requests_page.Review_unavailable -> "UNAVAILABLE"
  | Verification_requests_page.Review_not_reviewed -> "NOT_REVIEWED"
  | Verification_requests_page.Review_commit_failed -> "COMMIT_FAILED"
  | Verification_requests_page.Review_execution_pending -> "EXECUTION_PENDING"
  | Verification_requests_page.Review_execution_repair_required ->
      "EXECUTION_REPAIR_REQUIRED"
  | Verification_requests_page.Review_failed -> "FAILED"
  | Verification_requests_page.Review_cancelled -> "CANCELLED"
  | Verification_requests_page.Review_superseded -> "SUPERSEDED"

let verification_review_state_typ =
  Schema.enum "VerificationReviewState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (verification_review_state_name v) ~value:v)
         Verification_requests_page.all_of_review_state)

let verification_review_typ =
  Schema.obj "VerificationReview"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null verification_review_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Verification_requests_page.review) -> r.state)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Verification_requests_page.review) -> r.detail)
      ; Schema.field "actor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Verification_requests_page.review) -> r.actor)
      ]

let verification_request_typ =
  Schema.obj "VerificationRequest"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.request_id)
      ; Schema.field "taskId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.task_id)
      ; Schema.field "taskTitle"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.task_title)
      ; Schema.field "createdAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            (* The scan kept only requests whose time this can show. *)
            Masc_domain.iso8601_of_unix_seconds o.request.created_at)
      ; Schema.field "submittedBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.submitted_by)
      ; Schema.field "completionContract"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.completion_contract)
      ; Schema.field "requiredArtifacts"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.required_artifacts)
      ; Schema.field "submittedEvidence"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.submitted_evidence)
      ; Schema.field "requiredArtifactsError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.required_artifacts_error)
      ; Schema.field "submittedEvidenceError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.submitted_evidence_error)
      ; Schema.field "evidenceProjectionError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) ->
            o.request.evidence_projection_error)
      ; Schema.field "review"
          ~typ:(Schema.non_null verification_review_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Verification_requests_page.observed) -> o.review)
      ]

let verification_requests_typ =
  Schema.obj "VerificationRequestsResult"
    ~fields:
      [ Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Verification_requests_page.page) -> p.total)
      ; Schema.field "truncated"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Verification_requests_page.page) -> p.truncated)
      ; Schema.field "requests"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null verification_request_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Verification_requests_page.page) -> p.requests)
      ; Schema.field "backlogError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Verification_requests_page.page) ->
            Option.bind p.awaiting (fun a -> a.backlog_error))
      ; Schema.field "backlogRecovery"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Verification_requests_page.page) ->
            Option.bind p.awaiting (fun a -> a.backlog_recovery))
      ; Schema.field "awaitingUnresolvedTotal"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (p : Verification_requests_page.page) ->
            Option.map
              (fun (a : Verification_requests_page.awaiting_report) ->
                List.length a.unresolved)
              p.awaiting)
      ; Schema.field "unreadableTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Verification_requests_page.page) ->
            List.length p.unreadable)
      ]

(* ------------------------------------------------------------------------- *)
(* World Memory: what [GET /api/v1/memory/world] answers, read from the same *)
(* World_memory_view. Only what a screen draws: the shared active claims,    *)
(* their edges and contradictions, the digest, and each Librarian writer.    *)
(* ------------------------------------------------------------------------- *)

type world_memory_state =
  | World_memory_missing
  | World_memory_available
[@@deriving enumerate]

let world_memory_state_name = function
  | World_memory_missing -> "MISSING"
  | World_memory_available -> "AVAILABLE"

let world_memory_state_typ =
  Schema.enum "WorldMemoryState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (world_memory_state_name v) ~value:v)
         all_of_world_memory_state)

type world_memory_stage =
  | World_memory_stage_working
  | World_memory_stage_consolidated
  | World_memory_stage_canonical
  | World_memory_stage_superseded
  | World_memory_stage_molted
[@@deriving enumerate]

let world_memory_stage = function
  | World_memory_types.Working -> World_memory_stage_working
  | World_memory_types.Consolidated -> World_memory_stage_consolidated
  | World_memory_types.Canonical -> World_memory_stage_canonical
  | World_memory_types.Superseded -> World_memory_stage_superseded
  | World_memory_types.Molted -> World_memory_stage_molted

let world_memory_stage_name = function
  | World_memory_stage_working -> "WORKING"
  | World_memory_stage_consolidated -> "CONSOLIDATED"
  | World_memory_stage_canonical -> "CANONICAL"
  | World_memory_stage_superseded -> "SUPERSEDED"
  | World_memory_stage_molted -> "MOLTED"

let world_memory_stage_typ =
  Schema.enum "WorldMemoryStage"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (world_memory_stage_name v) ~value:v)
         all_of_world_memory_stage)

type world_memory_edge_kind =
  | World_memory_edge_supersedes
  | World_memory_edge_refines
  | World_memory_edge_contradicts
[@@deriving enumerate]

let world_memory_edge_kind = function
  | World_memory_types.Supersedes -> World_memory_edge_supersedes
  | World_memory_types.Refines -> World_memory_edge_refines
  | World_memory_types.Contradicts -> World_memory_edge_contradicts

let world_memory_edge_kind_name = function
  | World_memory_edge_supersedes -> "SUPERSEDES"
  | World_memory_edge_refines -> "REFINES"
  | World_memory_edge_contradicts -> "CONTRADICTS"

let world_memory_edge_kind_typ =
  Schema.enum "WorldMemoryEdgeKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (world_memory_edge_kind_name v) ~value:v)
         all_of_world_memory_edge_kind)

type world_memory_writer_state =
  | World_memory_writer_booting
  | World_memory_writer_retired
  | World_memory_writer_idle
  | World_memory_writer_asking
  | World_memory_writer_resting
  | World_memory_writer_refused_at_bottom
  | World_memory_writer_stopped
[@@deriving enumerate]

let world_memory_writer_state_name = function
  | World_memory_writer_booting -> "BOOTING"
  | World_memory_writer_retired -> "RETIRED"
  | World_memory_writer_idle -> "IDLE"
  | World_memory_writer_asking -> "ASKING"
  | World_memory_writer_resting -> "RESTING"
  | World_memory_writer_refused_at_bottom -> "REFUSED_AT_BOTTOM"
  | World_memory_writer_stopped -> "STOPPED"

let world_memory_writer_state_typ =
  Schema.enum "WorldMemoryWriterState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (world_memory_writer_state_name v) ~value:v)
         all_of_world_memory_writer_state)

(* The state and, for a stopped store, why it stopped. *)
let world_memory_writer_state : Keeper_memory_writer_health.state ->
    world_memory_writer_state * string option = function
  | Keeper_memory_writer_health.State_booting -> World_memory_writer_booting, None
  | State_retired -> World_memory_writer_retired, None
  | State_idle -> World_memory_writer_idle, None
  | State_asking -> World_memory_writer_asking, None
  | State_resting -> World_memory_writer_resting, None
  | State_refused_at_bottom -> World_memory_writer_refused_at_bottom, None
  | State_stopped reason -> World_memory_writer_stopped, Some reason

type world_memory_act =
  | World_memory_act_resume
  | World_memory_act_adopt
  | World_memory_act_restart_reading
  | World_memory_act_skip_item
  | World_memory_act_skip_line
[@@deriving enumerate]

let world_memory_act = function
  | Keeper_memory_writer_health.Act_resume -> World_memory_act_resume
  | Act_adopt -> World_memory_act_adopt
  | Act_restart_reading -> World_memory_act_restart_reading
  | Act_skip_item -> World_memory_act_skip_item
  | Act_skip_line -> World_memory_act_skip_line

let world_memory_act_name = function
  | World_memory_act_resume -> "RESUME"
  | World_memory_act_adopt -> "ADOPT"
  | World_memory_act_restart_reading -> "RESTART_READING"
  | World_memory_act_skip_item -> "SKIP_ITEM"
  | World_memory_act_skip_line -> "SKIP_LINE"

let world_memory_act_typ =
  Schema.enum "WorldMemoryAct"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (world_memory_act_name v) ~value:v)
         all_of_world_memory_act)

type world_memory_snapshot_kind =
  | World_memory_snapshot_present
  | World_memory_snapshot_absent
  | World_memory_snapshot_not_a_snapshot_file
  | World_memory_snapshot_not_read
[@@deriving enumerate]

let world_memory_snapshot_kind = function
  | Keeper_memory_writer_health.Snapshot_present _ -> World_memory_snapshot_present
  | Snapshot_fault Librarian_snapshot_fault.Absent -> World_memory_snapshot_absent
  | Snapshot_fault Not_a_snapshot_file -> World_memory_snapshot_not_a_snapshot_file
  | Snapshot_fault Not_read -> World_memory_snapshot_not_read

let world_memory_snapshot_kind_name = function
  | World_memory_snapshot_present -> "PRESENT"
  | World_memory_snapshot_absent -> "ABSENT"
  | World_memory_snapshot_not_a_snapshot_file -> "NOT_A_SNAPSHOT_FILE"
  | World_memory_snapshot_not_read -> "NOT_READ"

let world_memory_snapshot_kind_typ =
  Schema.enum "WorldMemorySnapshotKind"
    ~values:
      (List.map
         (fun v ->
            Schema.enum_value (world_memory_snapshot_kind_name v) ~value:v)
         all_of_world_memory_snapshot_kind)

let world_memory_snapshot_file_typ =
  Schema.obj "WorldMemorySnapshotFile"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null world_memory_snapshot_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_memory_writer_health.snapshot_file) ->
            world_memory_snapshot_kind f)
      ; Schema.field "sha"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_memory_writer_health.snapshot_file) ->
            match f with
            | Snapshot_present { sha; bytes = _ } -> Some sha
            | Snapshot_fault _ -> None)
      ; Schema.field "bytes"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (f : Keeper_memory_writer_health.snapshot_file) ->
            match f with
            | Snapshot_present { sha = _; bytes } -> Some bytes
            | Snapshot_fault _ -> None)
      ]

let world_memory_writer_typ =
  Schema.obj "WorldMemoryWriter"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((keeper, _) : string * Keeper_memory_writer_health.row) ->
            keeper)
      ; Schema.field "state"
          ~typ:(Schema.non_null world_memory_writer_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, row) : string * Keeper_memory_writer_health.row) ->
            fst (world_memory_writer_state row.state))
      ; Schema.field "stopReason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((_, row) : string * Keeper_memory_writer_health.row) ->
            snd (world_memory_writer_state row.state))
      ; Schema.field "availableActs"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null world_memory_act_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ ((_, row) : string * Keeper_memory_writer_health.row) ->
            List.map world_memory_act row.available_acts)
      ; Schema.field "snapshotFile"
          ~typ:world_memory_snapshot_file_typ
          ~args:Arg.[]
          ~resolve:(fun _ ((_, row) : string * Keeper_memory_writer_health.row) ->
            row.snapshot_file)
      ]

type world_memory_writers =
  { wm_error_count : int
  ; wm_warn_count : int
  ; wm_keepers : (string * Keeper_memory_writer_health.row) list
  }

let world_memory_writers_typ =
  Schema.obj "WorldMemoryWriters"
    ~fields:
      [ Schema.field "errorCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (w : world_memory_writers) -> w.wm_error_count)
      ; Schema.field "warnCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (w : world_memory_writers) -> w.wm_warn_count)
      ; Schema.field "keepers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null world_memory_writer_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (w : world_memory_writers) -> w.wm_keepers)
      ]

let world_memory_proposal_typ =
  Schema.obj "WorldMemoryProposal"
    ~fields:
      [ Schema.field "keeperId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : World_memory_types.proposal) -> p.keeper_id)
      ; Schema.field "sourceFactIds"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : World_memory_types.proposal) ->
            p.source_fact_ids)
      ]

let world_memory_claim_typ =
  Schema.obj "WorldMemoryClaim"
    ~fields:
      [ Schema.field "claimId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.fact_id)
      ; Schema.field "claim"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.claim)
      ; Schema.field "stage"
          ~typ:(Schema.non_null world_memory_stage_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) ->
            world_memory_stage f.lifecycle)
      ; Schema.field "supportingKeepers"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) ->
            World_memory_view.supporting_keepers f)
      ; Schema.field "supportCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) ->
            World_memory_view.support_count f)
      ; Schema.field "category"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) ->
            Keeper_memory_os_types.category_to_string f.category)
      ; Schema.field "scope"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) ->
            World_memory_types.scope_to_string f.scope)
      ; Schema.field "facets"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.facets)
      ; Schema.field "revision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.revision)
      ; Schema.field "createdSeq"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.created_seq)
      ; Schema.field "updatedSeq"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.updated_seq)
      ; Schema.field "proposals"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null world_memory_proposal_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (f : World_memory_types.world_fact) ->
            let scrubbed =
              World_memory_types.scrub_fact_for_workspace_reader f
            in
            World_memory_types.proposals_of_provenance scrubbed.provenance)
      ]

let world_memory_edge_typ =
  Schema.obj "WorldMemoryEdge"
    ~fields:
      [ Schema.field "fromFactId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : World_memory_types.world_edge) -> e.from_fact_id)
      ; Schema.field "toFactId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : World_memory_types.world_edge) -> e.to_fact_id)
      ; Schema.field "kind"
          ~typ:(Schema.non_null world_memory_edge_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : World_memory_types.world_edge) ->
            world_memory_edge_kind e.kind)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : World_memory_types.world_edge) -> e.reason)
      ; Schema.field "createdSeq"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : World_memory_types.world_edge) -> e.created_seq)
      ]

let world_memory_conflict_typ =
  Schema.obj "WorldMemoryConflict"
    ~fields:
      [ Schema.field "fromFactId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : World_memory_view.conflict) -> c.from_fact_id)
      ; Schema.field "toFactId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : World_memory_view.conflict) -> c.to_fact_id)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : World_memory_view.conflict) -> c.reason)
      ; Schema.field "members"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null world_memory_claim_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : World_memory_view.conflict) -> c.members)
      ]

let world_memory_digest_typ =
  Schema.obj "WorldMemoryDigest"
    ~fields:
      [ Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : World_memory_types.world_digest) -> d.digest_sha256)
      ; Schema.field "text"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : World_memory_types.world_digest) -> d.rendered)
      ; Schema.field "factCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : World_memory_types.world_digest) -> d.fact_count)
      ; Schema.field "digestRevision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : World_memory_types.world_digest) ->
            d.digest_revision)
      ; Schema.field "canonicalCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : World_memory_types.world_digest) ->
            d.canonical_count)
      ; Schema.field "wikiCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : World_memory_types.world_digest) ->
            d.wiki_count)
      ; Schema.field "artifactCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : World_memory_types.world_digest) ->
            d.artifact_count)
      ; Schema.field "resourceCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : World_memory_types.world_digest) ->
            d.resource_count)
      ]

type world_memory_change_kind =
  | World_memory_change_fact_upserted
  | World_memory_change_fact_lifecycle_changed
  | World_memory_change_edge_added
  | World_memory_change_index_upserted
  | World_memory_change_digest_committed
[@@deriving enumerate]

let world_memory_change_kind = function
  | World_memory_types.Fact_upserted -> World_memory_change_fact_upserted
  | World_memory_types.Fact_lifecycle_changed ->
      World_memory_change_fact_lifecycle_changed
  | World_memory_types.Edge_added -> World_memory_change_edge_added
  | World_memory_types.Index_upserted -> World_memory_change_index_upserted
  | World_memory_types.Digest_committed -> World_memory_change_digest_committed

let world_memory_change_kind_name = function
  | World_memory_change_fact_upserted -> "FACT_UPSERTED"
  | World_memory_change_fact_lifecycle_changed -> "FACT_LIFECYCLE_CHANGED"
  | World_memory_change_edge_added -> "EDGE_ADDED"
  | World_memory_change_index_upserted -> "INDEX_UPSERTED"
  | World_memory_change_digest_committed -> "DIGEST_COMMITTED"

let world_memory_change_kind_typ =
  Schema.enum "WorldMemoryChangeKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (world_memory_change_kind_name v) ~value:v)
         all_of_world_memory_change_kind)

let world_memory_change_typ =
  Schema.obj "WorldMemoryChange"
    ~fields:
      [ Schema.field "seq"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : World_memory_view.change) -> c.seq)
      ; Schema.field "kind"
          ~typ:(Schema.non_null world_memory_change_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : World_memory_view.change) ->
            world_memory_change_kind c.kind)
      ; Schema.field "factId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : World_memory_view.change) -> c.fact_id)
      ; Schema.field "summary"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : World_memory_view.change) -> c.summary)
      ; Schema.field "recordedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (c : World_memory_view.change) -> c.recorded_at)
      ]

type world_memory_log_available =
  { wml_last_committed_seq : int
  ; wml_committed_changes_count : int
  ; wml_recent : World_memory_view.change list
  }

let world_memory_log_available_typ =
  Schema.obj "WorldMemoryLogAvailable"
    ~fields:
      [ Schema.field "lastCommittedSeq"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : world_memory_log_available) ->
            l.wml_last_committed_seq)
      ; Schema.field "committedChangesCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (l : world_memory_log_available) ->
            l.wml_committed_changes_count)
      ; Schema.field "recent"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null world_memory_change_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : world_memory_log_available) -> l.wml_recent)
      ]

let world_memory_log_unavailable_typ =
  Schema.obj "WorldMemoryLogUnavailable"
    ~fields:
      [ Schema.field "error"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (err : World_memory_store.store_error) ->
            World_memory_store.error_to_string err)
      ]

let world_memory_log_typ :
    (ctx, [ `WorldMemoryLog ]) Schema.abstract_typ =
  Schema.union "WorldMemoryLog"

let world_memory_log_as_available =
  Schema.add_type world_memory_log_typ world_memory_log_available_typ

let world_memory_log_as_unavailable =
  Schema.add_type world_memory_log_typ world_memory_log_unavailable_typ

let wrap_world_memory_log = function
  | World_memory_view.Log_available
      { last_committed_seq; committed_changes_count; recent } ->
      world_memory_log_as_available
        { wml_last_committed_seq = last_committed_seq
        ; wml_committed_changes_count = committed_changes_count
        ; wml_recent = recent
        }
  | World_memory_view.Log_unavailable err ->
      world_memory_log_as_unavailable err

type world_memory_read =
  { wm_view : World_memory_view.t
  ; wm_writers : Keeper_memory_writer_health.section
  }

let world_memory_available (r : world_memory_read) =
  match r.wm_view with
  | World_memory_view.Missing -> None
  | World_memory_view.Available a -> Some a

let world_memory_typ =
  Schema.obj "WorldMemory"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null world_memory_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : world_memory_read) ->
            match r.wm_view with
            | World_memory_view.Missing -> World_memory_missing
            | World_memory_view.Available _ -> World_memory_available)
      ; Schema.field "digest"
          ~typ:world_memory_digest_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : world_memory_read) ->
            Option.bind (world_memory_available r)
              (fun (a : World_memory_view.available) -> a.digest))
      ; Schema.field "claims"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null world_memory_claim_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : world_memory_read) ->
            match world_memory_available r with
            | None -> []
            | Some a -> a.facts)
      ; Schema.field "edges"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null world_memory_edge_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : world_memory_read) ->
            match world_memory_available r with
            | None -> []
            | Some a -> a.edges)
      ; Schema.field "conflicts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null world_memory_conflict_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : world_memory_read) ->
            match world_memory_available r with
            | None -> []
            | Some a -> a.conflicts)
      ; Schema.field "writers"
          ~typ:world_memory_writers_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : world_memory_read) ->
            match r.wm_writers with
            | Keeper_memory_writer_health.Section_none_in_process -> None
            | Section_running { error_count; warn_count; keepers } ->
                Some
                  { wm_error_count = error_count
                  ; wm_warn_count = warn_count
                  ; wm_keepers = keepers
                })
      ; Schema.field "indexCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : world_memory_read) ->
            match world_memory_available r with
            | None -> 0
            | Some a -> a.index_count)
      ; Schema.field "log"
          ~typ:world_memory_log_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : world_memory_read) ->
            Option.map
              (fun (a : World_memory_view.available) ->
                wrap_world_memory_log a.log)
              (world_memory_available r))
      ]

(* ------------------------------------------------------------------------- *)
(* Skill catalog: what [GET /api/v1/skills] shows, as typed fields.          *)
(* ------------------------------------------------------------------------- *)

let skill_identity_typ =
  Schema.obj "SkillIdentity"
    ~fields:
      [ Schema.field "sourceId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (identity : Skill_reference.identity) ->
            Skill_reference.identity_source_id_to_string identity)
      ; Schema.field "packageId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (identity : Skill_reference.identity) ->
            Skill_reference.identity_package_id_to_string identity)
      ; Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (identity : Skill_reference.identity) -> identity.name)
      ]

let skill_reference_typ =
  Schema.obj "SkillReference"
    ~fields:
      [ Schema.field "identity"
          ~typ:(Schema.non_null skill_identity_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (reference : Skill_reference.t) -> reference.identity)
      ; Schema.field "contentRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference : Skill_reference.t) ->
            Skill_reference.content_revision_to_string reference.content_revision)
      ]

let skill_instruction_surface_typ =
  Schema.obj "SkillInstructionSurface"
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null skill_reference_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _profile, _diagnostics) -> reference)
      ; Schema.field "activationTool"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, (profile : Keeper_skill_observability.profile), _diagnostics) ->
            profile.activation_tool)
      ; Schema.field "execution"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, (profile : Keeper_skill_observability.profile), _diagnostics) ->
            Keeper_skill_observability.execution_label profile.surface)
      ; Schema.field "bodyBytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, (profile : Keeper_skill_observability.profile), _diagnostics) ->
            profile.body_bytes)
      ; Schema.field "diagnostics"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _profile, diagnostics) -> diagnostics)
      ]

let skill_unavailable_surface_typ =
  Schema.obj "SkillUnavailableSurface"
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null skill_reference_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _error) -> reference)
      ; Schema.field "error"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, error) -> error)
      ]

let skill_surface_typ : (ctx, [ `SkillSurface ]) Schema.abstract_typ =
  Schema.union "SkillSurface"

let skill_surface_as_instruction =
  Schema.add_type skill_surface_typ skill_instruction_surface_typ

let skill_surface_as_unavailable =
  Schema.add_type skill_surface_typ skill_unavailable_surface_typ

let wrap_skill_surface = function
  | Skill_catalog_view.Instruction { reference; profile; diagnostics } ->
      skill_surface_as_instruction (reference, profile, diagnostics)
  | Skill_catalog_view.Unavailable { reference; error } ->
      skill_surface_as_unavailable (reference, error)

let skill_shadow_typ =
  Schema.obj "SkillShadow"
    ~fields:
      [ Schema.field "winner"
          ~typ:(Schema.non_null skill_identity_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (shadow : Skill_catalog_snapshot.shadow) -> shadow.winner)
      ; Schema.field "shadowed"
          ~typ:(Schema.non_null skill_identity_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (shadow : Skill_catalog_snapshot.shadow) -> shadow.shadowed)
      ]

type skill_rejection_kind =
  | Skill_document_rejected
  | Skill_document_unreadable
  | Skill_exact_identity_duplicate
  | Skill_invalid_package_id

let skill_rejection_kind_of = function
  | Skill_catalog_snapshot.Document_rejected _ -> Skill_document_rejected
  | Skill_catalog_snapshot.Document_unreadable _ -> Skill_document_unreadable
  | Skill_catalog_snapshot.Exact_identity_duplicate _ ->
      Skill_exact_identity_duplicate
  | Skill_catalog_snapshot.Invalid_package_id _ -> Skill_invalid_package_id

let skill_rejection_kind_typ =
  Schema.enum "SkillRejectionKind"
    ~values:
      [ Schema.enum_value "DOCUMENT_REJECTED" ~value:Skill_document_rejected
      ; Schema.enum_value "DOCUMENT_UNREADABLE" ~value:Skill_document_unreadable
      ; Schema.enum_value "EXACT_IDENTITY_DUPLICATE"
          ~value:Skill_exact_identity_duplicate
      ; Schema.enum_value "INVALID_PACKAGE_ID" ~value:Skill_invalid_package_id
      ]

let skill_rejection_typ =
  Schema.obj "SkillRejection"
    ~fields:
      [ Schema.field "sourceId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (rejection : Skill_catalog_snapshot.rejection) ->
            Skill_source_config.source_id_to_string rejection.source_id)
      ; Schema.field "packageId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (rejection : Skill_catalog_snapshot.rejection) ->
            Option.map Skill_catalog_snapshot.package_id_to_string
              rejection.package_id)
      ; Schema.field "kind"
          ~typ:(Schema.non_null skill_rejection_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (rejection : Skill_catalog_snapshot.rejection) ->
            skill_rejection_kind_of rejection.reason)
      ]

let skill_catalog_ready_typ =
  Schema.obj "SkillCatalogReady"
    ~fields:
      [ Schema.field "snapshotRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (ready : Skill_catalog_view.ready) ->
            Skill_catalog_snapshot.snapshot_revision_to_string
              (Skill_catalog_snapshot.snapshot_revision ready.snapshot))
      ; Schema.field "surfaces"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null skill_surface_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (ready : Skill_catalog_view.ready) ->
            List.map wrap_skill_surface ready.surfaces)
      ; Schema.field "shadows"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null skill_shadow_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (ready : Skill_catalog_view.ready) ->
            Skill_catalog_snapshot.shadows ready.snapshot)
      ; Schema.field "rejections"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null skill_rejection_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (ready : Skill_catalog_view.ready) ->
            Skill_catalog_snapshot.rejections ready.snapshot)
      ]

let skill_catalog_unready_state_typ =
  Schema.enum "SkillCatalogUnreadyState"
    ~values:
      [ Schema.enum_value "INVALID_WORKSPACE"
          ~value:Skill_catalog_view.Invalid_workspace
      ; Schema.enum_value "NOT_REGISTERED" ~value:Skill_catalog_view.Not_registered
      ; Schema.enum_value "UNINITIALIZED" ~value:Skill_catalog_view.Uninitialized
      ]

let skill_catalog_unready_typ =
  Schema.obj "SkillCatalogUnready"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null skill_catalog_unready_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (state : Skill_catalog_view.unready) -> state)
      ]

let skill_catalog_typ : (ctx, [ `SkillCatalog ]) Schema.abstract_typ =
  Schema.union "SkillCatalog"

let skill_catalog_as_ready =
  Schema.add_type skill_catalog_typ skill_catalog_ready_typ

let skill_catalog_as_unready =
  Schema.add_type skill_catalog_typ skill_catalog_unready_typ

let wrap_skill_catalog = function
  | Skill_catalog_view.Ready ready -> skill_catalog_as_ready ready
  | Skill_catalog_view.Unready state -> skill_catalog_as_unready state

let schema : ctx Schema.schema =
  Schema.schema ~query_name:"Query" ~mutation_name:"Mutation"
    ~mutations:
      (patchbay_mutation_fields @ storage_mutation_fields @ save_wiki_page_mutation_fields
      @ web_push_mutation_fields)
    ([ Schema.io_field "node"
        ~typ:node_typ
        ~args:Arg.[ Arg.arg "id" ~typ:(Arg.non_null Arg.guid) ]
        ~resolve:(fun info () raw_id ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"node" with
          | Error msg -> Error msg
          | Ok live ->
              (match decode_global_id raw_id with
               | None -> Ok None
               | Some (node_type, domain_id) ->
                   (match
                      authorize_entry info.ctx ~parent:"Node"
                        ~field:(node_type_name node_type)
                    with
                    | Error msg -> Error msg
                    | Ok _ ->
                        (match node_type with
                         | Goal_node ->
                             (match load_goals_memoized live with
                              | Ok mg ->
                                  Ok
                                    (Option.map goal_as_node
                                       (StringMap.find_opt domain_id mg.mg_by_id))
                              | Error unavailable ->
                                  Error
                                    (Gql_field_error.Failed
                                       (Goal_store.unavailable_to_string
                                          unavailable)))
                         | Mcp_client_node ->
                             let rows, read_failures =
                               Domain_pool_ref.submit_io_or_inline
                                 ~name:__FUNCTION__ (fun () ->
                                   Workspace.get_active_agent_sources_observed
                                     live.workspace_config)
                             in
                             (match
                                List.find_opt
                                  (fun ((a : Masc_domain.agent), _) ->
                                    String.equal a.name domain_id)
                                  rows
                              with
                              | Some row -> Ok (Some (mcp_client_as_node row))
                              | None ->
                                  (match read_failures with
                                   | [] -> Ok None
                                   | failures ->
                                       Error
                                         (Gql_field_error.Failed
                                            (String.concat "; " failures))))
                         | Task_node ->
                             (match load_tasks_memoized live with
                              | Error detail -> Error (Gql_field_error.Failed detail)
                              | Ok mt ->
                                  (match
                                     StringMap.find_opt domain_id mt.mt_by_id
                                   with
                                   | Some task -> Ok (Some (task_as_node task))
                                   | None ->
                                       (* A finished Task moves from the
                                          backlog to the archive and keeps
                                          its id. The lookup taskInspection
                                          uses reads the backlog again after
                                          the archive misses: a Task restored
                                          from the archive is written to the
                                          backlog before its archive copy is
                                          dropped. *)
                                       Domain_pool_ref.submit_io_or_inline
                                         ~name:"Graphql_api.node.task_lookup"
                                         (fun () ->
                                           Workspace_query.read_task_inspection_r
                                             live.workspace_config
                                             ~task_id:domain_id)
                                       |> Result.map (function
                                            | Workspace_query.Inspected_task { task; _ } ->
                                                Some (task_as_node task)
                                            | Workspace_query.Task_unobserved
                                            | Workspace_query.Task_deletion_recorded _ ->
                                                None)
                                       |> Result.map_error Gql_field_error.failed))
                         | Verification_run_node ->
                             let vr = load_verification_runs_memoized live in
                             Ok
                               (Option.map verification_run_as_node
                                  (StringMap.find_opt domain_id vr.mvr_by_id))
                         | Keeper_group_node ->
                             (match parse_keeper_group_domain_id domain_id with
                              | None -> Ok None
                              | Some group_name_opt ->
                                  let kg = load_keeper_groups_memoized live in
                                  let found =
                                    match group_name_opt with
                                    | Some name ->
                                        StringMap.find_opt name kg.mkg_named
                                    | None -> kg.mkg_ungrouped
                                  in
                                  Ok (Option.map keeper_group_as_node found))
                         | Goal_verification_review_run_node ->
                             Ok
                               (Option.map goal_verification_review_run_as_node
                                  (retained_review_run live ~run_id:domain_id))
                         | Wiki_page_node ->
                             (match
                                Domain_pool_ref.submit_io_or_inline
                                  ~name:"Graphql_api.node.wiki_page_lookup"
                                  (fun () ->
                                    Wiki_detail_page.read
                                      ~base_path:live.workspace_config.base_path
                                      ~slug:domain_id)
                              with
                              | Ok page ->
                                  Ok
                                    (Some
                                       (wiki_page_as_node
                                          { wiki_base_path =
                                              live.workspace_config.base_path
                                          ; wiki_value = Wiki_page_detail page
                                          }))
                              | Error
                                  ( Wiki_detail_page.Invalid_slug _
                                  | Wiki_detail_page.Not_found _ ) -> Ok None
                              | Error
                                  (( Wiki_detail_page.Unreadable _
                                   | Wiki_detail_page.Unavailable _ ) as refused) ->
                                  Error (wiki_page_error refused))
                         | Keeper_tool_approval_node ->
                             (match
                                find_keeper_tool_approval domain_id live
                              with
                              | Error detail -> Error detail
                              | Ok found ->
                                  Ok
                                    (Option.map keeper_tool_approval_as_node
                                       found))))))
    ; Schema.io_field "planning"
        ~typ:(Schema.non_null planning_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"planning" with
          | Error msg -> Error msg
          | Ok live ->
              (match load_planning_cached live.workspace_config with
               | Ok (snapshot, Some stamp) ->
                   record_backing_stamp live stamp;
                   Ok (planning_as_snapshot snapshot)
               | Ok (snapshot, None) ->
                   taint_response_cache live;
                   Ok (planning_as_snapshot snapshot)
               | Error unavailable ->
                   taint_response_cache live;
                   Ok (planning_as_unavailable unavailable)))
    ; Schema.io_field "goals"
        ~typ:(Schema.non_null goals_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"goals" with
          | Error msg -> Error msg
          | Ok live -> (
              match Lazy.force live.pending_approvals_lookup with
              | Error err -> Ok (goals_as_approval_queue_unavailable err)
              | Ok pending_approvals -> (
                  match load_goals_memoized live with
                  | Error unavailable ->
                      Ok (goals_as_store_unavailable unavailable)
                  | Ok { mg_goals = goals; _ } -> (
                      match Lazy.force live.goal_links_lookup with
                      | Error detail ->
                          Ok
                            (goals_as_task_links_unavailable { detail; goals })
                      | Ok _table ->
                          Ok
                            (goals_as_snapshot
                               {
                                 generated_at = Masc_domain.now_iso ();
                                 goals;
                                 pending_approvals_total =
                                   List.length pending_approvals;
                                 rollup = Goal_store.compute_rollup goals;
                               })))))
    ; Schema.io_field "keeperGroups"
        ~typ:(Schema.non_null keeper_groups_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperGroups"
          with
          | Error msg -> Error msg
          | Ok live ->
              (match
                 (try
                    Ok (load_keeper_groups_memoized live).mkg_snapshot
                  with exn -> Error (Printexc.to_string exn))
               with
               | Ok snapshot -> Ok (keeper_groups_as_snapshot snapshot)
               | Error detail ->
                   Ok (keeper_groups_as_unavailable detail)))
    ; Schema.io_field "verificationRuns"
        ~typ:(Schema.non_null verification_runs_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"verificationRuns"
          with
          | Error msg -> Error msg
          | Ok live ->
              (match
                 (try
                    Ok
                      {
                        vr_generated_at = Masc_domain.now_iso ();
                        vr_runs =
                          (load_verification_runs_memoized live).mvr_runs;
                      }
                  with exn -> Error (Printexc.to_string exn))
               with
               | Ok snapshot -> Ok (verification_runs_as_snapshot snapshot)
               | Error detail ->
                   Ok (verification_runs_as_unavailable detail)))
    ; Schema.io_field "verificationRocq"
        ~typ:(Schema.non_null (Graphql_rocq.snapshot_type ()))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"verificationRocq" with
          | Error msg -> Error msg
          | Ok live ->
              memoize "verification_rocq" live.verification_rocq_cache (fun () ->
                let now = Time_compat.now () in
                match Time_codec.rfc3339_of_unix_checked now with
                | Error _ -> Error "Verification clock outside RFC 3339 range"
                | Ok generated_at ->
                  let report = lazy (
                    observe_memo_load "rocq_report";
                    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                      (fun () -> Dashboard_rocq.snapshot_at ~now))
                  in
                  Ok Graphql_rocq.{ generated_at; report })
              |> Result.map_error Gql_field_error.failed)
    ; Schema.io_field "verificationEvidence"
        ~doc:
          "One verification request's submitted evidence, read as the operator \
           the caller is. Both ids must name exactly one request."
        ~typ:(Schema.non_null verification_evidence_typ)
        ~args:
          Arg.
            [ Arg.arg "taskId" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "verificationId" ~typ:(Arg.non_null Arg.string)
            ]
        ~resolve:(fun info () task_id verification_id ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"verificationEvidence"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* Reads the request record and its filed bodies. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                (fun () ->
                  Workspace_verification_operator_evidence.inspect
                    ~base_path:live.workspace_config.base_path
                    ~operator_id:
                      (Auth_gate.actor_of_principal
                         live.caller.Auth_gate.principal)
                    ~task_id ~verification_id)
              |> Result.map_error Gql_field_error.failed)
    ; Schema.io_field "verificationSummary"
        ~typ:(Schema.non_null verification_summary_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"verificationSummary"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* [Verification_summary.read] shares [Verification_requests_page]'s
                 single-flight listing and offloads uncached walks to the domain
                 pool after coalescing concurrent callers. *)
              Ok
                (match
                   Verification_summary.read
                     ~base_path:live.workspace_config.base_path
                 with
                 | Error detail ->
                     verification_summary_as_unavailable detail
                 | Ok summary ->
                     verification_summary_as_snapshot
                       {
                         vs_generated_at = Masc_domain.now_iso ();
                         vs_summary = summary;
                         vs_fd_observation = Keeper_fd_pressure.observation ();
                       }))
    ; Schema.io_field "verificationRequests"
        ~typ:(Schema.non_null verification_requests_typ)
        ~args:
          Arg.
            [ Arg.arg "view" ~typ:(Arg.non_null verification_requests_view_arg_typ)
            ; Arg.arg "limit" ~typ:Arg.int
            ; Arg.arg "offset" ~typ:Arg.int
            ; Arg.arg "taskId" ~typ:Arg.string
            ]
        ~resolve:(fun info () view limit offset task_id ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"verificationRequests"
          with
          | Error msg -> Error msg
          | Ok live -> (
              (* A negative offset is refused, not rounded to the first page:
                 a reader paging forward would otherwise re-read page one and
                 conclude it had reached the end. *)
              match offset with
              | Some n when n < 0 ->
                  Error
                    (Gql_field_error.Failed
                       (Printf.sprintf "offset %d must be a non-negative integer" n))
              | Some _ | None ->
                  let config = live.workspace_config in
                  let task_id =
                    match Option.map String.trim task_id with
                    | None | Some "" -> None
                    | Some id -> Some id
                  in
                  (* Only [Ask_awaiting] reads the backlog; [Ask_all] coalesces
                     via [Verification.list_projected] before entering the pool. *)
                  let resolved_view =
                    match view with
                    | Verification_requests_page.Ask_all ->
                        Verification_requests_page.All_requests
                    | Verification_requests_page.Ask_awaiting ->
                        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                          (fun () ->
                            Verification_requests_page.queue_view ~config view)
                  in
                  Result.map_error
                    (fun detail ->
                      Gql_field_error.Failed
                        ("verification requests unavailable: " ^ detail))
                    (Verification_requests_page.read_page
                       ~base_path:config.base_path ?task_id ?limit ?offset
                       ~view:resolved_view ())))
    ; Schema.io_field "goalVerificationRuns"
        ~typ:(Schema.non_null goal_verification_runs_snapshot_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query"
              ~field:"goalVerificationRuns"
          with
          | Error msg -> Error msg
          | Ok live ->
              Ok
                {
                  gvr_generated_at = Masc_domain.now_iso ();
                  gvr_rows = (load_goal_verification_runs_memoized live).mgvr_rows;
                })
    ; Schema.io_field "laneRuns"
        ~doc:
          "The newest runs retained by the exact output, Task verification and \
           Goal verification registries, newest first. limit defaults to 50 \
           and is at most 200."
        ~typ:(Schema.non_null (Schema.list (Schema.non_null lane_run_typ)))
        ~args:
          Arg.
            [ Arg.arg "limit" ~typ:Arg.int
            ; Arg.arg "laneId" ~typ:Arg.string
            ; Arg.arg "runKind" ~typ:lane_run_kind_arg_typ
            ; Arg.arg "status" ~typ:lane_run_status_filter_arg_typ
            ; Arg.arg "cursor" ~typ:Arg.string
            ]
        ~resolve:(fun info () limit lane_id run_kind status cursor ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"laneRuns" with
          | Error msg -> Error msg
          | Ok live ->
              select_lane_runs_page live ~limit ~lane_id ~run_kind ~status ~cursor
              |> Result.map (fun page -> page.lrp_runs))
    ; Schema.io_field "laneRunsPage"
        ~doc:
          "Paged view of retained exact output, Task verification and Goal \
           verification runs with total count, hasMore, and opaque keyset \
           cursor."
        ~typ:(Schema.non_null lane_run_page_typ)
        ~args:
          Arg.
            [ Arg.arg "limit" ~typ:Arg.int
            ; Arg.arg "laneId" ~typ:Arg.string
            ; Arg.arg "runKind" ~typ:lane_run_kind_arg_typ
            ; Arg.arg "status" ~typ:lane_run_status_filter_arg_typ
            ; Arg.arg "cursor" ~typ:Arg.string
            ]
        ~resolve:(fun info () limit lane_id run_kind status cursor ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"laneRunsPage"
          with
          | Error msg -> Error msg
          | Ok live ->
              select_lane_runs_page live ~limit ~lane_id ~run_kind ~status ~cursor)
    ; Schema.io_field "laneRun"
        ~doc:
          "Detail view with exact input/output payloads and payload \
           availability for one retained standalone lane run."
        ~typ:(Schema.non_null lane_run_detail_result_typ)
        ~args:Arg.[ Arg.arg "runId" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () run_id ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"laneRun" with
          | Error msg -> Error msg
          | Ok live -> (
              let run_id = String.trim run_id in
              if String.equal run_id "" then
                Error (Gql_field_error.Failed "runId is required")
              else
                let snapshot = load_lane_runs_memoized live in
                match lookup_lane_run snapshot ~run_id with
                | Retained_lane_runs.Lookup_not_found ->
                    Ok (lane_run_detail_as_not_found run_id)
                | Retained_lane_runs.Lookup_ambiguous ->
                    Ok
                      (lane_run_detail_as_ambiguous
                         ( run_id
                         , "multiple standalone run registries contain " ^ run_id
                         ))
                | Retained_lane_runs.Lookup_found run ->
                    Ok
                      (lane_run_detail_as_found
                         { lrdf_generated_at = snapshot.mlr_generated_at
                         ; lrdf_run = Retained_lane_runs.row run
                         ; lrdf_payload = Retained_lane_runs.payload_of run
                         })))
    ; runtime_observables_field
    ; Schema.io_field "repositories"
        ~typ:(Schema.non_null (Schema.list (Schema.non_null repository_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"repositories" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (* Reads the repository store file. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Repo_store.load_all ~base_path
                  |> Result.map
                       (List.map (fun repository ->
                            {
                              repository;
                              repository_resolved_local_path =
                                Repo_store.local_path ~base_path repository;
                            }))
                  |> Result.map_error Gql_field_error.failed))
    ; Schema.io_field "mcpClients"
        ~typ:(Schema.non_null mcp_clients_snapshot_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"mcpClients" with
          | Error msg -> Error msg
          | Ok live ->
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     let rows, read_failures =
                       Workspace.get_active_agent_sources_observed
                         live.workspace_config
                     in
                     let sorted =
                       List.sort
                         (fun ((a : Masc_domain.agent), _)
                              ((b : Masc_domain.agent), _) ->
                           String.compare a.name b.name)
                         rows
                     in
                     {
                       mcp_generated_at = Masc_domain.now_iso ();
                       mcp_clients = sorted;
                       mcp_read_failures = read_failures;
                     })))
    ; Schema.io_field "workspaceMemoryLedger"
        ~typ:(Schema.non_null workspace_memory_ledger_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"workspaceMemoryLedger"
          with
          | Error msg -> Error msg
          | Ok live -> (
              let base_path = live.workspace_config.base_path in
              let now = Time_compat.now () in
              let state = Atomic.get workspace_memory_ledger_cache in
              match StringMap.find_opt base_path state.wmc_entries with
              | Some entry when is_workspace_memory_entry_live ~now entry ->
                  record_backing_stamp live
                    (Stamp_workspace_memory_ledger
                       {
                         base_path;
                         gen = state.wmc_gen;
                         entry_id = entry.wm_entry_id;
                       });
                  Ok entry.wm_value
              | Some _ | None -> (
                  (* Reads the ledger file and every Keeper memory store. *)
                  let loaded =
                    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                      (fun () ->
                        let start_gen =
                          (Atomic.get workspace_memory_ledger_cache).wmc_gen
                        in
                        let read_started_at = Time_compat.now () in
                        match Workspace_memory_ledger_view.observe ~base_path with
                        | Error _ as err -> err
                        | Ok view ->
                            let has_unavailable_fact facts =
                              List.exists
                                (fun (f : Workspace_memory_ledger_view.fact_row) ->
                                  match f.source_state with
                                  | Workspace_memory_ledger_view.Source_unavailable
                                    ->
                                      true
                                  | Workspace_memory_ledger_view.Source_present
                                  | Workspace_memory_ledger_view.Source_absent ->
                                      false)
                                facts
                            in
                            let should_cache =
                              match view with
                              | Workspace_memory_ledger_view.Ledger_missing -> true
                              | Workspace_memory_ledger_view.Ledger_available
                                  {
                                    source_resolution =
                                      Workspace_memory_ledger_view.Sources_resolved;
                                    facts;
                                    _;
                                  } ->
                                  not (has_unavailable_fact facts)
                              | Workspace_memory_ledger_view.Ledger_available
                                  {
                                    source_resolution =
                                      Workspace_memory_ledger_view.Sources_unavailable
                                        _;
                                    _;
                                  } ->
                                  false
                            in
                            let stamp =
                              if should_cache then (
                                let entry_id = next_backing_entry_id () in
                                let sweep_now = Time_compat.now () in
                                let committed =
                                  atomic_update_workspace_memory_cache_committed
                                    workspace_memory_ledger_cache (fun cur ->
                                      if cur.wmc_gen <> start_gen then None
                                      else
                                        match
                                          StringMap.find_opt base_path
                                            cur.wmc_entries
                                        with
                                        | Some existing
                                          when is_workspace_memory_entry_live
                                                 ~now:sweep_now existing
                                               && existing.wm_cached_at
                                                  > read_started_at ->
                                            None
                                        | Some _ | None ->
                                            Some
                                              {
                                                wmc_gen = cur.wmc_gen;
                                                wmc_entries =
                                                  insert_bounded_workspace_memory_cache
                                                    ~now:sweep_now base_path
                                                    {
                                                      wm_cached_at =
                                                        read_started_at;
                                                      wm_entry_id = entry_id;
                                                      wm_value = view;
                                                    }
                                                    cur.wmc_entries;
                                              })
                                in
                                if committed then
                                  Some
                                    (Stamp_workspace_memory_ledger
                                       { base_path; gen = start_gen; entry_id })
                                else None)
                              else None
                            in
                            Ok (view, stamp))
                  in
                  match loaded with
                  | Error err ->
                      taint_response_cache live;
                      Error (Gql_field_error.Failed err)
                  | Ok (view, Some stamp) ->
                      record_backing_stamp live stamp;
                      Ok view
                  | Ok (view, None) ->
                      taint_response_cache live;
                      Ok view)))
    ; Schema.io_field "keeperToolApprovals"
        ~typ:
          (Schema.non_null
             (Schema.list (Schema.non_null keeper_tool_approval_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperToolApprovals"
          with
          | Error msg -> Error msg
          | Ok live -> visible_keeper_tool_approvals live)
    ; Schema.io_field "keeperLateApprovalAttempts"
        ~typ:(Schema.non_null keeper_late_approval_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperLateApprovalAttempts"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* The late-approval store holds the projection in memory: no
                 file is read here, so this stays off the I/O pool. *)
              (match
                 Keeper_late_approval.uncertain_attempts
                   (Keeper_late_approval.shared ())
                   ~base_path:live.workspace_config.base_path
               with
               | Ok attempts -> Ok (late_approval_as_attempts attempts)
               | Error (Keeper_late_approval.Corrupt_journal _) ->
                   Ok (late_approval_as_unavailable Laur_corrupt_journal)
               | Error (Keeper_late_approval.Journal_unavailable _) ->
                   Ok (late_approval_as_unavailable Laur_journal_unavailable)))
    ; Schema.io_field "prompts"
        ~typ:(Schema.non_null prompt_catalog_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"prompts" with
          | Error msg -> Error msg
          | Ok _live ->
              (* Resolving every prompt reads its markdown file, so the
                 listing runs on the I/O pool. *)
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     {
                       pc_prompts = Prompt_registry.list_prompt_items ();
                       pc_held_back = Prompt_registry.held_back_overrides ();
                     })))
    ; Schema.io_field "keeperToolApprovalModes"
        ~typ:(Schema.non_null keeper_tool_approval_modes_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperToolApprovalModes"
          with
          | Error msg -> Error msg
          | Ok live -> visible_keeper_tool_approval_modes live)
    ; Schema.io_field "boardHearths"
        ~typ:(Schema.non_null (Schema.list (Schema.non_null board_hearth_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"boardHearths" with
          | Error msg -> Error msg
          | Ok live -> read_board_hearths live)
    ; Schema.io_field "asyncRequests"
        ~typ:(Schema.non_null async_requests_observation_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"asyncRequests"
          with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (match
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     Keeper_msg_async.read_durable_active_inventory ~base_path)
               with
               | Error failure ->
                   Ok (async_observation_as_unavailable
                         (async_inventory_failure_of failure))
               | Ok (inventory : Keeper_msg_async.durable_active_inventory) ->
                   (* Ownership reads the pending table under an Eio mutex, so
                      it runs here on the request fiber, not on the I/O pool. *)
                   let ownership_of =
                     Keeper_msg_async.worker_ownership_resolver ~base_path
                       inventory.entries
                   in
                   (* NDT-OK: wall-clock feeds only the presented elapsed
                      seconds of requests still in flight. *)
                   let now = Time_compat.now () in
                   Ok (async_observation_as_ready
                         { arr_requests =
                             List.map
                               (fun entry ->
                                 { ar_entry = entry
                                 ; ar_ownership = ownership_of entry
                                 ; ar_now = now
                                 })
                               inventory.entries
                         ; arr_record_errors =
                             List.length inventory.record_errors
                         })))
    ; Schema.io_field "cacheStats"
        ~typ:(Schema.non_null dashboard_cache_stats_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"cacheStats" with
          | Error msg -> Error msg
          | Ok live ->
              (* Reads the in-memory Dashboard_cache snapshot; no file is read. *)
              (match live.read_cache_stats with
               | Some read -> Ok (read ())
               | None ->
                   Error
                     (Gql_field_error.Failed
                        "Dashboard cache stats reader is not configured")))
    ; Schema.io_field "runtimeDefaults"
        ~typ:(Schema.non_null runtime_defaults_snapshot_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"runtimeDefaults"
          with
          | Error msg -> Error msg
          | Ok _live ->
              (* Reads the runtime snapshot held in memory: no file is read,
                 so this does not go to the I/O pool as its neighbours do. *)
              Ok (load_runtime_defaults_snapshot ()))
    ; Schema.io_field "runtimeResolved"
        ~typ:(Schema.non_null runtime_resolved_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"runtimeResolved"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* Reads the runtime snapshot and the quota cells held in
                 memory, and lists the keeper directory, as the REST
                 builder does. *)
              Ok
                { rr_generated_at = Masc_domain.now_iso ()
                ; rr_view =
                    Runtime_resolved_view.load
                      ~now:(Time_compat.now ())
                      ~config:live.workspace_config
                })
    ; Schema.io_field "personIntegrations"
        ~typ:
          (Schema.non_null (Schema.list (Schema.non_null person_integration_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"personIntegrations"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* Reads runtime.toml, as the REST route does; an unreadable file
                 is the error, as it is that route's 503. *)
              Person_integrations_view.load
                ~base_path:live.workspace_config.base_path
              |> Result.map_error Gql_field_error.failed)
    ; Schema.io_field "personalKeepers"
        ~typ:
          (Schema.non_null (Schema.list (Schema.non_null personal_keeper_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"personalKeepers"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* The Keepers of the person the caller is, read from the
                 authorization state of the request. The gate has refused a
                 service already; the match names it all the same. *)
              (match live.authz_state, live.caller.Auth_gate.principal with
               | None, (Authz_types.Principal.Human _ | Authz_types.Principal.Service _) ->
                   Error
                     (Gql_field_error.Failed
                        "Query.personalKeepers needs the authorization state, which this entry point did not supply")
               | Some _, Authz_types.Principal.Service _ ->
                   Error (Gql_field_error.Forbidden "only a person owns Keepers")
               | Some state, Authz_types.Principal.Human user_id ->
                   Ok (Personal_keepers_view.load state user_id)))
    ; Schema.io_field "providerAccounts"
        ~typ:(Schema.non_null provider_accounts_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"providerAccounts"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* The accounts and Runtimes of the person the caller is, read
                 as the REST list reads them. The gate has refused a service
                 already; the match names it all the same. *)
              (match live.authz_state, live.caller.Auth_gate.principal with
               | None, (Authz_types.Principal.Human _ | Authz_types.Principal.Service _) ->
                   Error
                     (Gql_field_error.Failed
                        "Query.providerAccounts needs the authorization state, which this entry point did not supply")
               | Some _, Authz_types.Principal.Service _ ->
                   Error
                     (Gql_field_error.Forbidden
                        "only a person owns provider accounts")
               | Some state, Authz_types.Principal.Human user_id ->
                   (match
                      Provider_accounts_view.load_of_person
                        ~base_path:live.workspace_config.base_path state user_id
                    with
                    | Ok view -> Ok view
                    | Error error ->
                        Error
                          (Gql_field_error.Failed
                             (Provider_accounts_view.error_message error)))))
    ; Schema.io_field "runtimeAccounts"
        ~typ:(Schema.non_null (Schema.list (Schema.non_null runtime_account_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"runtimeAccounts"
          with
          | Error msg -> Error msg
          | Ok _live ->
              (* Reads the runtime snapshot, the quota cells and the usage
                 table held in memory, as the REST route does: no file is
                 read, so this does not go to the I/O pool. *)
              let view = Runtime_accounts_view.load ~now:(Time_compat.now ()) in
              Ok
                (List.map
                   (fun account ->
                     { ra_since = view.Runtime_accounts_view.since
                     ; ra_account = account
                     })
                   view.Runtime_accounts_view.accounts))
    ; Schema.io_field "presets"
        ~typ:(Schema.non_null presets_listing_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"presets" with
          | Error msg -> Error msg
          | Ok live ->
              (* Loads every saved preset to list it, so it runs on the I/O pool. *)
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     Prompt_preset.list
                       ~base_path:live.workspace_config.base_path)))
    ; Schema.io_field "preset"
        ~typ:(Schema.non_null preset_detail_result_typ)
        ~args:Arg.[ Arg.arg "name" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () raw_name ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"preset" with
          | Error msg -> Error msg
          | Ok live ->
              let name = String.trim raw_name in
              if String.equal name "" then
                Error (Gql_field_error.Failed "name is required")
              else if not (Prompt_preset.is_valid_name name) then
                Error (Gql_field_error.Failed ("invalid preset name: " ^ raw_name))
              else
                let base_path = live.workspace_config.base_path in
                (* Reads preset files (cached by stat version), compares saved
                   settings against durable workspace files, and resolves prompt
                   file locations, so it runs on the I/O pool. *)
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                    match Prompt_preset.load_detail ~base_path name with
                    | Prompt_preset.Preset_invalid_name invalid ->
                        Error
                          (Gql_field_error.Failed
                             ("invalid preset name: " ^ invalid))
                    | Prompt_preset.Preset_not_found missing ->
                        Ok (preset_detail_as_not_found missing)
                    | Prompt_preset.Preset_unavailable { name; reason } ->
                        Ok (preset_detail_as_unavailable (name, reason))
                    | Prompt_preset.Preset_loaded snapshot ->
                        let pdf_directory =
                          Prompt_preset.source_directory ~base_path snapshot
                        in
                        let pdf_saved_settings =
                          Prompt_preset.matches_saved_settings ~base_path
                            snapshot
                        in
                        let pdf_prompt_files =
                          List.map
                            (fun (entry : Prompt_override_persistence.entry) ->
                              let resolved =
                                Prompt_registry.resolve_prompt entry.key
                              in
                              { ppf_key = entry.key
                              ; ppf_path = resolved.Prompt_registry.file_path
                              ; ppf_source = resolved.Prompt_registry.source
                              })
                            snapshot.prompt_overrides
                        in
                        let pdf_default_prompts =
                          Prompt_preset.compare_defaults snapshot
                        in
                        Ok
                          (preset_detail_as_found
                             { pdf_snapshot = snapshot
                             ; pdf_directory
                             ; pdf_saved_settings
                             ; pdf_prompt_files
                             ; pdf_default_prompts
                             })))
    ; Schema.io_field "skills"
        ~typ:(Schema.non_null skill_catalog_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"skills" with
          | Error msg -> Error msg
          | Ok live ->
              (* Reads the published snapshot; no file is scanned. *)
              Ok
                (wrap_skill_catalog
                   (Skill_catalog_view.read
                      ~base_path:live.workspace_config.base_path)))
    ; Schema.io_field "runtimeMetrics"
        ~typ:(Schema.non_null runtime_metrics_observation_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"runtimeMetrics"
          with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (* Shares single-flight kept cursors with REST/model-metrics
                 readers and offloads the actual scan onto the pool after
                 coalescing concurrent callers. *)
              (match Runtime_metrics_history.history_now ~base_path with
               | _, Model_inference_metrics.Runtime_history_unavailable error ->
                   Ok (runtime_metrics_as_unavailable error)
               | observed_at, Runtime_history_ready ready ->
                   Ok
                     (runtime_metrics_as_ready
                        { rmr_observed_at = observed_at; rmr_history = ready })))
    ; Schema.io_field "gateConnectors"
        ~typ:
          (Schema.non_null
             (Schema.list (Schema.non_null gate_connector_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"gateConnectors"
          with
          | Error msg -> Error msg
          | Ok _live ->
              (* A snapshot reads the binding store and the audit tail, so it
                 runs on the I/O pool. The order is the registry's, as on the
                 REST route. *)
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     List.map
                       (fun (module C : Channel_gate_connector.S) ->
                         { gcr_connector_id = C.connector_id
                         ; gcr_display_name = C.display_name
                         ; gcr_channel = C.channel
                         ; gcr_snapshot =
                             C.snapshot ~audit_limit:gate_connector_audit_limit
                               ()
                         })
                       (Channel_gate_connector.all ()))))
    ; Schema.io_field "gateConnectorNames"
        ~typ:(Schema.non_null gate_connector_names_typ)
        ~args:
          Arg.
            [ Arg.arg "connector" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "scope"
                ~typ:(Arg.non_null gate_connector_name_scope_arg_typ)
            ; Arg.arg "afterId" ~typ:Arg.string
            ; Arg.arg "limit" ~typ:Arg.int
            ]
        ~resolve:(fun info () connector scope after_id limit ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"gateConnectorNames"
          with
          | Error msg -> Error msg
          | Ok live -> (
              (* The route reads the name as a lowercase id. *)
              let connector = String.lowercase_ascii (String.trim connector) in
              if String.equal connector "" then
                Error (Gql_field_error.Failed "connector is required")
              else
                match Channel_gate_connector.find connector with
                | None ->
                    Error
                      (Gql_field_error.Failed ("unknown connector: " ^ connector))
                | Some _ ->
                    let base_dir = live.workspace_config.base_path in
                    let keeper_scope =
                      keeper_scope_of_gate_connector_name_scope scope
                    in
                    let after_id = Option.bind after_id non_blank in
                    let limit =
                      Option.value
                        ~default:Keeper_connector_names.default_page_limit limit
                      |> max 1
                      |> min Keeper_connector_names.max_page_limit
                    in
                    Ok
                      (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                         (fun () ->
                           { gcn_connector_id = connector
                           ; gcn_scope = scope
                           ; gcn_after_id = after_id
                           ; gcn_page =
                               Keeper_connector_names.page
                                 (Keeper_connector_names.entries ~base_dir
                                    ~connector ~scope:keeper_scope)
                                 ~offset:0 ~after_id ~limit
                           }))))
    ; Schema.io_field "keeperBoardAttention"
        ~typ:(Schema.non_null keeper_board_attention_typ)
        ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () keeper ->
          match
            authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperBoardAttention"
          with
          | Error msg -> Error msg
          | Ok live -> (
              (* The route judges the Keeper's private-read right before it
                 looks at the name. *)
              match live.reads_keeper with
              | None ->
                  Error (Gql_field_error.Failed "Keeper read judge is not configured")
              | Some reads_keeper ->
                  if not (reads_keeper keeper) then
                    Error
                      (Gql_field_error.Forbidden
                         "caller is not authorized for this Keeper")
                  else if not (Keeper_config.validate_name keeper) then
                    Error
                      (Gql_field_error.Failed
                         (Keeper_config.invalid_name_error keeper))
                  else
                    Ok
                      (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                         (fun () ->
                           Keeper_board_attention_status.read
                             ~base_path:live.workspace_config.base_path
                             ~keeper_names:[ keeper ]))))
    ; Schema.io_field "keeperWaitingInventory"
        ~typ:(Schema.non_null keeper_waiting_inventory_typ)
        ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () keeper ->
          match
            authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperWaitingInventory"
          with
          | Error msg -> Error msg
          | Ok live ->
              read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                  Server_keeper_waiting_inventory.keeper_summary_for_keeper
                    live.workspace_config ~keeper_name:keeper))
    ; Schema.io_field "keeperToolStats"
        ~typ:(Schema.non_null keeper_tool_stats_typ)
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "windowHours" ~typ:Arg.int
            ]
        ~resolve:(fun info () keeper window_hours ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperToolStats"
          with
          | Error msg -> Error msg
          | Ok live ->
              read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                  Keeper_tool_stats.read
                    ~masc_root:(Workspace.masc_dir live.workspace_config)
                    ~keeper_name:keeper
                    ~window_hours:
                      (Keeper_tool_stats.clamp_window_hours
                         (Option.value
                            ~default:Keeper_tool_stats.default_window_hours
                            window_hours))))
    ; Schema.io_field "keeperToolCalls"
        ~typ:(Schema.non_null keeper_tool_calls_typ)
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "limit" ~typ:Arg.int
            ]
        ~resolve:(fun info () keeper limit ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperToolCalls"
          with
          | Error msg -> Error msg
          | Ok live -> (
              let limit =
                Option.value ~default:Keeper_tool_call_view.default_limit limit
                |> max 1
                |> min Keeper_tool_call_view.max_limit
              in
              match
                read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                    Keeper_tool_call_view.read_page ~config:live.workspace_config
                      ~keeper_name:keeper ~limit)
              with
              | Error msg -> Error msg
              | Ok (Error error) ->
                  Error
                    (Gql_field_error.Failed
                       (Keeper_tool_call_view.error_message error))
              | Ok (Ok page) -> Ok page))
    ; Schema.io_field "keeperToolCallsByExecutionIds"
        ~typ:
          (Schema.non_null
             (Schema.list (Schema.non_null keeper_tool_call_typ)))
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "executionIds"
                ~typ:(Arg.non_null (Arg.list (Arg.non_null Arg.string)))
            ]
        ~resolve:(fun info () keeper execution_ids ->
          match
            authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperToolCallsByExecutionIds"
          with
          | Error msg -> Error msg
          | Ok live -> (
              match
                read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                    Keeper_tool_call_view.read_by_execution_ids
                      ~config:live.workspace_config ~keeper_name:keeper
                      ~execution_ids)
              with
              | Error msg -> Error msg
              | Ok (Error error) ->
                  Error
                    (Gql_field_error.Failed
                       (Keeper_tool_call_view.error_message error))
              | Ok (Ok rows) -> Ok rows))
    ; Schema.io_field "keeperFailedTurns"
        ~typ:(Schema.non_null keeper_failed_turns_typ)
        ~args:
          Arg.
            [ Arg.arg "keepers"
                ~typ:(Arg.non_null (Arg.list (Arg.non_null Arg.string)))
            ]
        ~resolve:(fun info () keepers ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperFailedTurns"
          with
          | Error msg -> Error msg
          | Ok live -> read_keeper_failed_turns live keepers)
    ; Schema.io_field "keeperTurnRecords"
        ~typ:(Schema.non_null keeper_turn_records_typ)
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "limit" ~typ:Arg.int
            ]
        ~resolve:(fun info () keeper limit ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperTurnRecords"
          with
          | Error msg -> Error msg
          | Ok live ->
              let limit =
                Option.value ~default:Server_keeper_turn_records.default_limit
                  limit
                |> max 1
                |> min Server_dashboard_http_keeper_read_limits.trajectory_max_limit
              in
              Result.join
                (read_readable_keeper ~submit:Domain_pool_ref.submit_cpu_or_inline
                   ~name:__FUNCTION__ live keeper (fun () ->
                     let store =
                       Keeper_types_support.keeper_turn_record_store
                         live.workspace_config keeper
                     in
                     match Server_keeper_turn_records.read ~store ~limit with
                     | Error error ->
                         Error
                           (Gql_field_error.Failed
                              (Dated_jsonl.read_error_to_string error))
                     | Ok (records, skipped_rows) ->
                         Ok { keeper; skipped_rows; records })))
    ; Schema.io_field "keeperCheckpoints"
        ~typ:(Schema.non_null keeper_checkpoints_typ)
        ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () keeper ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperCheckpoints"
          with
          | Error msg -> Error msg
          | Ok live ->
              Result.join
                (read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                     match
                       Keeper_checkpoint_inventory.read live.workspace_config
                         keeper
                     with
                     | Ok inventory -> Ok { keeper; inventory }
                     | Error (Keeper_checkpoint_inventory.Meta_unreadable msg)
                       -> Error (Gql_field_error.Failed msg)
                     | Error Keeper_checkpoint_inventory.Keeper_not_found ->
                         Error
                           (Gql_field_error.Failed
                              (Printf.sprintf "keeper %S not found" keeper)))))
    ; Schema.io_field "keeperPromptCaptures"
        ~typ:(Schema.non_null prompt_capture_index_typ)
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "limit" ~typ:Arg.int
            ]
        ~resolve:(fun info () keeper limit ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperPromptCaptures"
          with
          | Error msg -> Error msg
          | Ok live ->
              let limit =
                Option.value ~default:Keeper_prompt_capture.default_index_limit
                  limit
                |> max 1
                |> min Server_dashboard_http_keeper_read_limits.trajectory_max_limit
              in
              Result.join
                (read_readable_keeper ~submit:Domain_pool_ref.submit_cpu_or_inline
                   ~name:__FUNCTION__ live keeper (fun () ->
                     match
                       Keeper_prompt_capture.list_recent
                         ~config:live.workspace_config ~keeper ~limit
                     with
                     | Ok page -> Ok page
                     | Error error ->
                         Error
                           (Gql_field_error.Failed
                              (Keeper_prompt_capture.read_error_to_string error)))))
    ; Schema.io_field "publishedArtifactChecks"
        ~typ:(Schema.non_null artifact_checks_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query"
              ~field:"publishedArtifactChecks"
          with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (* Listing reads every check record file, so it runs on the
                 I/O pool. *)
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     match Published_artifact_check_store.list ~base_path with
                     | Ok listing -> artifact_checks_as_listing listing
                     | Error error ->
                         artifact_checks_as_unavailable
                           (Published_artifact_check_store.error_message error))))
    ; Schema.io_field "runtimeConfigRaw"
        ~typ:(Schema.non_null runtime_config_raw_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"runtimeConfigRaw"
          with
          | Error msg -> Error msg
          | Ok _live ->
              (* Resolves the runtime.toml path and reads the file. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                (fun () -> Runtime.load_config_observation ())
              |> Result.map_error Gql_field_error.failed)
    ; Schema.io_field "workspaceMemoryContext"
        ~typ:(Schema.non_null workspace_memory_context_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"workspaceMemoryContext"
          with
          | Error msg -> Error msg
          | Ok live -> (
              let base_path = live.workspace_config.base_path in
              let now = Time_compat.now () in
              let state = Atomic.get workspace_memory_context_cache in
              match StringMap.find_opt base_path state.wmc_entries with
              | Some entry when is_workspace_memory_entry_live ~now entry ->
                  record_backing_stamp live
                    (Stamp_workspace_memory_context
                       {
                         base_path;
                         gen = state.wmc_gen;
                         entry_id = entry.wm_entry_id;
                       });
                  Ok entry.wm_value
              | Some _ | None -> (
                  (* Reads the Keeper directory and every Keeper memory store. *)
                  let view, stamp =
                    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                      (fun () ->
                        let start_gen =
                          (Atomic.get workspace_memory_context_cache).wmc_gen
                        in
                        let read_started_at = Time_compat.now () in
                        let view =
                          Workspace_memory_context.observe ~base_path
                        in
                        let is_observation_unavailable = function
                          | Workspace_memory_context.Unavailable _ -> true
                          | Workspace_memory_context.Missing
                          | Workspace_memory_context.Available _ ->
                              false
                        in
                        let should_cache =
                          match view.Workspace_memory_context.discovery with
                          | Error _ -> false
                          | Ok keepers ->
                              not
                                (List.exists
                                   (fun (k : Workspace_memory_context.keeper) ->
                                     is_observation_unavailable k.ordinary
                                     || is_observation_unavailable k.source_bound)
                                   keepers)
                        in
                        let stamp =
                          if should_cache then (
                            let entry_id = next_backing_entry_id () in
                            let sweep_now = Time_compat.now () in
                            let committed =
                              atomic_update_workspace_memory_cache_committed
                                workspace_memory_context_cache (fun cur ->
                                  if cur.wmc_gen <> start_gen then None
                                  else
                                    match
                                      StringMap.find_opt base_path
                                        cur.wmc_entries
                                    with
                                    | Some existing
                                      when is_workspace_memory_entry_live
                                             ~now:sweep_now existing
                                           && existing.wm_cached_at
                                              > read_started_at ->
                                        None
                                    | Some _ | None ->
                                        Some
                                          {
                                            wmc_gen = cur.wmc_gen;
                                            wmc_entries =
                                              insert_bounded_workspace_memory_cache
                                                ~now:sweep_now base_path
                                                {
                                                  wm_cached_at = read_started_at;
                                                  wm_entry_id = entry_id;
                                                  wm_value = view;
                                                }
                                                cur.wmc_entries;
                                          })
                            in
                            if committed then
                              Some
                                (Stamp_workspace_memory_context
                                   { base_path; gen = start_gen; entry_id })
                            else None)
                          else None
                        in
                        (view, stamp))
                  in
                  (match stamp with
                   | Some s -> record_backing_stamp live s
                   | None -> taint_response_cache live);
                  Ok view)))
    ; Schema.io_field "runtimeParams"
        ~typ:(Schema.non_null (Schema.list (Schema.non_null runtime_param_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"runtimeParams"
          with
          | Error msg -> Error msg
          | Ok _live ->
              (* The registry sits behind an Eio mutex that only a fiber may
                 take, so this stays on the request fiber and does not go to
                 the pool. The rows come back sorted by key. *)
              Ok (Runtime_params.registry ()))
    ; Schema.io_field "keeperMetrics"
        ~typ:(Schema.non_null keeper_metrics_typ)
        ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () keeper ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperMetrics"
          with
          | Error msg -> Error msg
          | Ok live ->
              Result.join
                (read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                     match
                       Keeper_metrics_window.read live.workspace_config
                         ~keeper_name:keeper
                     with
                     | Ok metrics -> Ok { keeper; metrics }
                     | Error (Keeper_metrics_window.Store_unavailable detail) ->
                         Error (Gql_field_error.Failed detail)
                     | Error Keeper_metrics_window.Projection_disagrees ->
                         Error
                           (Gql_field_error.Failed
                              "metrics projection row count disagrees with the \
                               read window"))))
    ; Schema.io_field "taskLoop"
        ~typ:(Schema.non_null task_loop_result_typ)
        ~args:
          Arg.[ Arg.arg "window" ~typ:(Arg.non_null task_loop_window_arg_typ) ]
        ~resolve:(fun info () window ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"taskLoop" with
          | Error msg -> Error msg
          | Ok live ->
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     load_task_loop_result live.workspace_config window)))
    ; Schema.io_field "setupInventory"
        ~typ:(Schema.non_null setup_inventory_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"setupInventory" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (* Reads runtime.toml and the clients' login files. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  match Runtime_setup_batch.observe_inventory ~base_path with
                  | Error _ ->
                      Error
                        (Gql_field_error.Failed
                           "Runtime configuration is unavailable.")
                  | Ok (_revision, observation) -> (
                      match Runtime_toml.parse_string observation.source_text with
                      | Error _ ->
                          Error
                            (Gql_field_error.Failed
                               "Runtime configuration needs correction.")
                      | Ok config ->
                          Ok
                            {
                              setup_default_runtime_id =
                                config.default_runtime_id;
                              setup_integrations =
                                Runtime_wizard_inventory.integrations
                                  ~include_credential_references:false config;
                              setup_account_emails =
                                Runtime_account_email.observe_providers
                                  ~read:Runtime_account_email.read_account
                                  config.providers;
                            })))
    ; Schema.io_field "harnessHealth"
        ~typ:(Schema.non_null harness_health_snapshot_typ)
        ~args:
          Arg.
            [ Arg.arg "since" ~typ:Arg.string
            ; Arg.arg "until" ~typ:Arg.string
            ]
        ~resolve:(fun info () since until ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"harnessHealth"
          with
          | Error msg -> Error msg
          | Ok live -> (
              match validate_harness_health_window ~since ~until with
              | Error msg ->
                  taint_response_cache live;
                  Error (Gql_field_error.Failed msg)
              | Ok (since, until) -> (
                  let base_path = live.workspace_config.base_path in
                  let key : Harness_health_cache_key.t =
                    { Harness_health_cache_key.base_path; since; until }
                  in
                  let now = Time_compat.now () in
                  let state = Atomic.get harness_health_cache in
                  match HarnessHealthCacheMap.find_opt key state.hhc_entries with
                  | Some entry when is_harness_health_entry_live ~now entry ->
                      record_backing_stamp live
                        (Stamp_harness_health
                           {
                             base_path;
                             since;
                             until;
                             gen = state.hhc_gen;
                             entry_id = entry.hh_entry_id;
                           });
                      Ok entry.hh_snapshot
                  | Some _ | None ->
                      let snapshot, stamp =
                        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                          (fun () ->
                            let start_gen =
                              (Atomic.get harness_health_cache).hhc_gen
                            in
                            let read_started_at = Time_compat.now () in
                            let snapshot =
                              load_harness_health_snapshot ?since ?until
                                ~base_path ()
                            in
                            let entry_id = next_backing_entry_id () in
                            let sweep_now = Time_compat.now () in
                            let committed =
                              atomic_update_harness_health_cache_committed
                                (fun cur ->
                                  if cur.hhc_gen <> start_gen then None
                                  else
                                    match
                                      HarnessHealthCacheMap.find_opt key
                                        cur.hhc_entries
                                    with
                                    | Some existing
                                      when is_harness_health_entry_live
                                             ~now:sweep_now existing
                                           && existing.hh_cached_at
                                              > read_started_at ->
                                        None
                                    | Some _ | None ->
                                        Some
                                          {
                                            hhc_gen = cur.hhc_gen;
                                            hhc_entries =
                                              insert_bounded_harness_health_cache
                                                ~now:sweep_now key
                                                {
                                                  hh_cached_at = read_started_at;
                                                  hh_entry_id = entry_id;
                                                  hh_snapshot = snapshot;
                                                }
                                                cur.hhc_entries;
                                          })
                            in
                            let stamp =
                              if committed then
                                Some
                                  (Stamp_harness_health
                                     {
                                       base_path;
                                       since;
                                       until;
                                       gen = start_gen;
                                       entry_id;
                                     })
                              else None
                            in
                            (snapshot, stamp))
                      in
                      (match stamp with
                       | Some s -> record_backing_stamp live s
                       | None -> taint_response_cache live);
                      Ok snapshot)))
    ; Schema.io_field "gateToolEvents"
        ~typ:(Schema.non_null gate_tool_events_typ)
        ~args:Arg.[ Arg.arg "windowMinutes" ~typ:Arg.int ]
        ~resolve:(fun info () window_minutes ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"gateToolEvents"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* The rejection ring and the approval queue are both held in
                 memory: no file is read here, so this stays off the I/O
                 pool. *)
              Ok
                (Keeper_gate_tool_events.read
                   ~base_path:live.workspace_config.base_path
                   ~window_minutes:
                     (gate_tool_events_window_minutes window_minutes)
                   ()))
    ; Schema.io_field "tuiPreferences"
        ~typ:(Schema.non_null tui_preferences_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"tuiPreferences" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (* Reads runtime.toml. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Ok
                    (Tui_preference.read_settings
                       ~path:
                         (Config_dir_resolver.runtime_toml_path_for_base_path
                            ~base_path))))
    ; Schema.io_field "toolQuality"
        ~typ:(Schema.non_null tool_quality_typ)
        ~args:
          Arg.
            [ Arg.arg "n" ~typ:Arg.int
            ; Arg.arg "windowHours" ~typ:Arg.float
            ]
        ~resolve:(fun info () n window_hours ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"toolQuality"
          with
          | Error msg -> Error msg
          | Ok _live ->
              read_tool_quality
                (Tool_quality.bounded_sampling ?n ?window_hours ()))
    ; Schema.io_field "keeperEfficiency"
        ~typ:(Schema.non_null keeper_efficiency_month_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperEfficiency"
          with
          | Error msg -> Error msg
          | Ok live ->
              let masc_root = Workspace.masc_dir live.workspace_config in
              let month =
                Keeper_efficiency.month_of_unix_time (Unix.time ())
              in
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  ledger_read_result (fun () ->
                      Keeper_efficiency.read_month ~masc_root ~month)))
    ; Schema.io_field "keeperCosts"
        ~typ:(Schema.non_null keeper_cost_window_typ)
        ~args:Arg.[ Arg.arg "windowMinutes" ~typ:(Arg.non_null Arg.int) ]
        ~resolve:(fun info () window_minutes ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperCosts"
          with
          | Error msg -> Error msg
          | Ok live ->
              (match live.keeper_costs with
               | None ->
                   Error
                     (Gql_field_error.Failed
                        "Keeper costs reader is not configured")
               | Some read ->
                   read ~window_minutes |> Result.map_error Gql_field_error.failed))
    ; Schema.io_field "keeperGatewaySpend"
        ~typ:(Schema.non_null keeper_gateway_spend_window_typ)
        ~args:Arg.[ Arg.arg "days" ~typ:(Arg.non_null Arg.int) ]
        ~resolve:(fun info () days ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"keeperGatewaySpend"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* The ledger keeps [jsonl_retention_days] days (1 or more), and
                 a window longer than that reads days that no longer exist. *)
              let retention_days =
                Env_config_runtime_services.Maintenance.jsonl_retention_days ()
              in
              if days < 1 || days > retention_days then
                Error
                  (Gql_field_error.Failed
                     (Printf.sprintf "days must be between 1 and %d, got %d"
                        retention_days days))
              else
                let masc_root = Workspace.masc_dir live.workspace_config in
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () ->
                    ledger_read_result (fun () ->
                        Keeper_efficiency.read_gateway_spend_window ~masc_root
                          ~now:(Unix.time ()) ~days)))
    ; Schema.io_field "runtimeProbe"
        ~typ:(Schema.non_null runtime_probe_typ)
        ~args:Arg.[ Arg.arg "force" ~typ:Arg.bool ]
        ~resolve:(fun info () force ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"runtimeProbe"
          with
          | Error msg -> Error msg
          | Ok live ->
              (match live.runtime_probe with
               | None ->
                   Error
                     (Gql_field_error.Failed
                        "Runtime probe reader is not configured")
               | Some read ->
                   Ok (read ~force:(Option.value force ~default:false))))
    ; Schema.io_field "toolSeries"
        ~typ:(Schema.non_null tool_series_typ)
        ~args:
          Arg.
            [ Arg.arg "bucket" ~typ:(Arg.non_null tool_series_width_arg_typ)
            ; Arg.arg "sinceHours" ~typ:Arg.int
            ; Arg.arg "utcOffsetMin" ~typ:Arg.int
            ; Arg.arg "toolName" ~typ:Arg.string
            ]
        ~resolve:(fun info () width since_hours utc_offset_min tool_name ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"toolSeries"
          with
          | Error msg -> Error msg
          | Ok live ->
              (match live.tool_series with
               | None ->
                   Error
                     (Gql_field_error.Failed
                        "Tool series reader is not configured")
               | Some read ->
                   read
                     ~since_hours:
                       (Float.of_int
                          (Option.value since_hours
                             ~default:tool_series_default_since_hours))
                     ~width ?utc_offset_min ?tool_name ()
                   |> Result.map_error Gql_field_error.failed))
    ; Schema.io_field "modelsMetrics"
        ~typ:(Schema.non_null models_metrics_typ)
        ~args:
          Arg.
            [ Arg.arg "windowMinutes" ~typ:(Arg.non_null Arg.int)
            ; Arg.arg "bucketMinutes" ~typ:Arg.int
            ]
        ~resolve:(fun info () window_minutes bucket_minutes ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"modelsMetrics"
          with
          | Error msg -> Error msg
          | Ok live ->
              (match live.models_metrics with
               | None ->
                   Error
                     (Gql_field_error.Failed
                        "Models metrics reader is not configured")
               | Some read ->
                   read ~window_minutes
                     ~bucket_minutes:(Option.value bucket_minutes ~default:0)
                   |> Result.map_error Gql_field_error.failed))
    ; Schema.io_field "tasks"
        ~typ:(Schema.non_null tasks_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"tasks" with
          | Error msg -> Error msg
          | Ok live ->
              (match load_tasks_memoized live with
               | Error detail -> Ok (tasks_as_backlog_unavailable detail)
               | Ok mt ->
                   Ok
                     (tasks_as_snapshot
                        {
                          ts_generated_at = Masc_domain.now_iso ();
                          ts_tasks = mt.mt_tasks;
                          ts_backlog = compute_task_backlog_counts mt.mt_tasks;
                        })))
    ; Schema.io_field "repositoryPulls"
        ~typ:(Schema.non_null repository_pulls_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            authorize_entry info.ctx ~parent:"Query" ~field:"repositoryPulls"
          with
          | Error msg -> Error msg
          | Ok _live -> Ok (Repository_pulls.current ()))
    ; Schema.io_field "wikiIndex"
        ~typ:(Schema.non_null wiki_index_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"wikiIndex" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (* Reads every page file and the log. *)
              (match
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () -> Wiki_index_page.read ~base_path ())
               with
               | Ok index ->
                   Ok { wiki_index_base = base_path; wiki_index = index }
               | Error (Wiki_index_page.Unavailable msg) ->
                   Error
                     (Gql_field_error.Failed ("wiki index unavailable: " ^ msg))))
    ; Schema.io_field "wikiPages"
        ~typ:(Schema.non_null (Schema.list wiki_page_typ))
        ~args:
          Arg.
            [ Arg.arg "slugs"
                ~typ:(Arg.non_null (Arg.list (Arg.non_null Arg.string)))
            ]
        ~resolve:(fun info () slugs ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"wikiPages" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (match
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () -> Wiki_index_page.read ~base_path ())
               with
               | Error (Wiki_index_page.Unavailable msg) ->
                   Error (Gql_field_error.Failed ("wiki index unavailable: " ^ msg))
               | Ok index ->
                   let pages = wiki_page_row_map ~base_path index.pages in
                   Ok (List.map (fun slug -> StringMap.find_opt slug pages) slugs)))
    ; Schema.io_field "wikiLog"
        ~typ:(Schema.non_null wiki_log_typ)
        ~args:Arg.[ Arg.arg "limit" ~typ:Arg.int ]
        ~resolve:(fun info () limit ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"wikiLog" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (* Reads log.md from disk. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Wiki_log_page.read ?limit ~base_path ()
                  |> Result.map_error Gql_field_error.failed))
    ; Schema.io_field "wikiLint"
        ~typ:(Schema.non_null wiki_lint_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"wikiLint" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (* Reads every page file and the log. *)
              (match
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () -> Wiki_lint_page.read ~base_path ())
               with
               | Ok lint -> Ok lint
               | Error (Wiki_lint_page.Invalid_page msg) ->
                   Error (Gql_field_error.Failed msg)
               | Error (Wiki_lint_page.Unavailable msg) ->
                   Error
                     (Gql_field_error.Failed ("wiki lint unavailable: " ^ msg))))
    ; Schema.io_field "wikiPage"
        ~typ:(Schema.non_null wiki_page_typ)
        ~args:Arg.[ Arg.arg "slug" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () slug ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"wikiPage" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              (* Reads every page file, for the backlinks and the lint. *)
              (match
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () -> Wiki_detail_page.read ~base_path ~slug)
               with
               | Ok page ->
                   Ok
                     { wiki_base_path = base_path
                     ; wiki_value = Wiki_page_detail page
                     }
               | Error (Wiki_detail_page.Unavailable detail) ->
                   Error
                     (Gql_field_error.Failed ("wiki page unavailable: " ^ detail))
               | Error
                   (( Wiki_detail_page.Invalid_slug _
                    | Wiki_detail_page.Not_found _
                    | Wiki_detail_page.Unreadable _ ) as refused) ->
                   Error
                     (Gql_field_error.Failed
                        (Wiki_detail_page.error_message refused))))
    ; Schema.io_field "wikiSearch"
        ~typ:(Schema.non_null wiki_search_typ)
        ~args:
          Arg.
            [ Arg.arg "limit" ~typ:Arg.int
            ; Arg.arg "query" ~typ:(Arg.non_null Arg.string)
            ]
        ~resolve:(fun info () limit query ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"wikiSearch" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.workspace_config.base_path in
              if String.equal (String.trim query) ""
              then Error (Gql_field_error.Failed "query must not be blank")
              else
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  match Wiki_lint_page.analyse ~base_path with
                  | Error detail ->
                      Error
                        (Gql_field_error.Failed
                           ("wiki pages unavailable: " ^ detail))
                  | Ok analysis ->
                    (match Wiki_search.search_loaded ?limit ~query analysis.loaded with
                     | Error Wiki_search.Blank_query ->
                         Error (Gql_field_error.Failed "query must not be blank")
                     | Error (Wiki_search.Pages_unavailable detail) ->
                         Error
                           (Gql_field_error.Failed
                              ("wiki pages unavailable: " ^ detail))
                     | Ok found ->
                       attach_wiki_search_hits ~base_path
                         (Wiki_index_page.of_analysis ~base_path analysis)
                         found)))
    ; Schema.io_field "worldMemory"
        ~typ:(Schema.non_null world_memory_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize_entry info.ctx ~parent:"Query" ~field:"worldMemory" with
          | Error msg -> Error msg
          | Ok live -> (
              (* The writer rows name Keepers, so each is judged by the
                 caller's per-Keeper read right; an entry point without a
                 judge fails the read rather than listing every Keeper. *)
              match live.reads_keeper with
              | None ->
                  Error (Gql_field_error.Failed "Keeper read judge is not configured")
              | Some visible ->
                  let config = live.workspace_config in
                  (* Reads world_memory.db, and each writer's turn log. *)
                  (match
                     Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                       (fun () ->
                          Result.map
                            (fun wm_view ->
                               { wm_view
                               ; wm_writers =
                                   Keeper_memory_writer_health.section
                                     ~visible ~config
                               })
                            (World_memory_view.read ~base_path:config.base_path))
                   with
                   | Ok read -> Ok read
                   | Error err ->
                       Error
                         (Gql_field_error.Failed
                            ("world memory db unavailable: "
                             ^ World_memory_store.error_to_string err)))))
    ]
    @ patchbay_query_fields
    @ [ keeper_identity_connections_field
      ; keeper_addon_subscriptions_field
      ; dashboard_shell_field
      ; host_disk_field
      ; shared_storage_field
      ]
    @ storage_candidate_fields
    @ board_query_fields
    @ gate_query_fields
    @ published_artifacts_query_fields
    @ dashboard_gate_fields
    @ sandboxes_query_fields
    @ keepers_query_fields
    @ candle_query_fields
    @ runtime_tools_usage_query_fields
    @ logs_and_keeper_memory_query_fields
    @ ops_core_query_fields
    @ lane_addons_query_fields
    @ web_push_query_fields)

(* ------------------------------------------------------------------------- *)
(* Introspection-driven schema index, SDL printer, and upfront validator     *)
(* ------------------------------------------------------------------------- *)

(* Eagerly built at module initialization (zero disk I/O) so OCaml 5 domains
   never race on Stdlib.Lazy.force. *)
let schema_meta : Graphql_schema_meta.t =
  match Graphql_parser.parse Graphql_schema_meta.introspection_query with
  | Error err -> invalid_arg ("internal introspection parse failed: " ^ err)
  | Ok doc ->
      (match Schema.execute schema Introspection_only doc with
       | Ok (`Response json) ->
           Graphql_schema_meta.of_introspection_response json
       | Ok (`Stream _) -> invalid_arg "internal introspection returned stream"
       | Error err ->
           invalid_arg
             ("internal introspection failed: " ^ Yojson.Basic.to_string err))

let cached_sdl : string = Graphql_schema_meta.sdl schema_meta

let sdl () = cached_sdl

let validate_document ?(allow_mutations = true) ?operation_name
    (doc : Graphql_parser.document) =
  Result.map ignore
    (Graphql_schema_meta.validate_document schema_meta ~allow_mutations
       ?operation_name doc)

(* ------------------------------------------------------------------------- *)
(* Request execution                                                         *)
(* ------------------------------------------------------------------------- *)

let graphql_error message =
  Yojson.Basic.to_string
    (`Assoc [ ("errors", `List [ `Assoc [ ("message", `String message) ] ]) ])

let parse_raw_variables = function
  | None | Some `Null -> Ok []
  | Some (`Assoc fields) -> Ok fields
  | Some _ -> Error "variables must be a JSON object"

let normalize_operation_name = function
  | None | Some "" -> None
  | Some name -> Some name

let parse_query_safe query =
  try Graphql_parser.parse query
  with Failure msg -> Error ("Invalid query literal: " ^ msg)

module Validated_doc_cache_key = struct
  type t = {
    vdc_query : string;
    vdc_allow_mutations : bool;
    vdc_operation_name : string option;
  }

  let compare a b =
    let c = Bool.compare a.vdc_allow_mutations b.vdc_allow_mutations in
    if c <> 0 then c
    else
      let c = Option.compare String.compare a.vdc_operation_name b.vdc_operation_name in
      if c <> 0 then c
      else String.compare a.vdc_query b.vdc_query
end

module ValidatedDocCacheMap = Map.Make (Validated_doc_cache_key)

(* Static AST eligibility check for the generation-stamped response cache.
   Only read-only Query operations whose reachable root fields are strictly in
   the verified pure [CanReadState]-only backing-cache set qualify. For
   [planning], any selection on [Goal] is additionally restricted to pure
   snapshot fields (excluding live-lookup fields like [criterionReview],
   [verification], [measurement], [tasks], [activity], [verificationRuns]). *)
let is_can_read_state_query_field (field : string) : bool =
  match
    List.find_opt
      (fun (p, f, _) -> String.equal p "Query" && String.equal f field)
      field_permissions
  with
  | Some (_, _, Holds perm) -> perm = Masc_domain.CanReadState
  | Some (_, _, (Owns_provider | Owns_keeper)) | None -> false

let pure_goal_snapshot_fields : StringSet.t =
  StringSet.of_list
    [
      "__typename";
      "id";
      "goalId";
      "criterionRevision";
      "title";
      "measure";
      "procedure";
      "dueDate";
      "priority";
      "phase";
      "lastReviewNote";
      "lastReviewAt";
      "createdAt";
      "updatedAt";
      (* Constant for a Goal ([Operator_wait_push.pushed Goal_confirmation]).
         It leaves this set if that judgment ever reads state the planning
         stamp does not cover, such as the authorization zone. *)
      "pushedToOperator";
    ]

let pure_planning_leaf_fields : StringSet.t =
  StringSet.of_list
    [
      "__typename";
      "generatedAt";
      "rollup";
      "taskBacklog";
      "reason";
      "field";
      "file";
      "mirror";
      "resetStep";
    ]

let collect_doc_fragments (doc : Graphql_parser.document) :
    Graphql_parser.fragment StringMap.t =
  List.fold_left
    (fun acc def ->
      match def with
      | Graphql_parser.Operation _ -> acc
      | Graphql_parser.Fragment frag -> StringMap.add frag.name frag acc)
    StringMap.empty doc

let rec is_pure_goal_selection_set ~frag_map ~visiting
    (selections : Graphql_parser.selection list) : bool =
  List.for_all
    (function
      | Graphql_parser.Field f -> StringSet.mem f.name pure_goal_snapshot_fields
      | Graphql_parser.InlineFragment inf -> (
          match inf.type_condition with
          | None | Some "Goal" | Some "Node" ->
              is_pure_goal_selection_set ~frag_map ~visiting inf.selection_set
          | Some _ -> false)
      | Graphql_parser.FragmentSpread spread -> (
          if StringSet.mem spread.name visiting then false
          else
            match StringMap.find_opt spread.name frag_map with
            | None -> false
            | Some (frag : Graphql_parser.fragment) -> (
                match frag.type_condition with
                | "Goal" | "Node" ->
                    is_pure_goal_selection_set ~frag_map
                      ~visiting:(StringSet.add spread.name visiting)
                      frag.selection_set
                | _ -> false)))
    selections

let rec is_pure_planning_selection_set ~frag_map ~visiting
    (selections : Graphql_parser.selection list) : bool =
  List.for_all
    (function
      | Graphql_parser.Field f ->
          if String.equal f.name "goals" then
            is_pure_goal_selection_set ~frag_map ~visiting:StringSet.empty
              f.selection_set
          else StringSet.mem f.name pure_planning_leaf_fields
      | Graphql_parser.InlineFragment inf -> (
          match inf.type_condition with
          | None | Some "PlanningResult" | Some "PlanningSnapshot"
          | Some "GoalStoreUnavailable" ->
              is_pure_planning_selection_set ~frag_map ~visiting
                inf.selection_set
          | Some _ -> false)
      | Graphql_parser.FragmentSpread spread -> (
          if StringSet.mem spread.name visiting then false
          else
            match StringMap.find_opt spread.name frag_map with
            | None -> false
            | Some (frag : Graphql_parser.fragment) -> (
                match frag.type_condition with
                | "PlanningResult" | "PlanningSnapshot" | "GoalStoreUnavailable"
                  ->
                    is_pure_planning_selection_set ~frag_map
                      ~visiting:(StringSet.add spread.name visiting)
                      frag.selection_set
                | _ -> false)))
    selections

let cacheable_root_fields_of_operation (doc : Graphql_parser.document)
    (op : Graphql_parser.operation) : string list =
  match op.optype with
  | Graphql_parser.Mutation | Graphql_parser.Subscription -> []
  | Graphql_parser.Query ->
      let frag_map = collect_doc_fragments doc in
      let rec walk ~visiting acc = function
        | [] -> Some acc
        | sel :: rest -> (
            match sel with
            | Graphql_parser.Field f -> (
                match f.name with
                | "__typename" -> walk ~visiting acc rest
                | ("workspaceMemoryLedger" | "workspaceMemoryContext"
                  | "harnessHealth") as name
                  when is_can_read_state_query_field name ->
                    walk ~visiting (StringSet.add name acc) rest
                | "planning"
                  when is_can_read_state_query_field "planning"
                       && is_pure_planning_selection_set ~frag_map
                            ~visiting:StringSet.empty f.selection_set ->
                    walk ~visiting (StringSet.add "planning" acc) rest
                | _ -> None)
            | Graphql_parser.InlineFragment inf -> (
                match inf.type_condition with
                | None | Some "Query" -> (
                    match walk ~visiting acc inf.selection_set with
                    | None -> None
                    | Some acc' -> walk ~visiting acc' rest)
                | Some _ -> None)
            | Graphql_parser.FragmentSpread spread -> (
                if StringSet.mem spread.name visiting then None
                else
                  match StringMap.find_opt spread.name frag_map with
                  | None -> None
                  | Some (frag : Graphql_parser.fragment) ->
                      if String.equal frag.type_condition "Query" then
                        match
                          walk
                            ~visiting:(StringSet.add spread.name visiting)
                            acc frag.selection_set
                        with
                        | None -> None
                        | Some acc' -> walk ~visiting acc' rest
                      else None))
      in
      (match walk ~visiting:StringSet.empty StringSet.empty op.selection_set with
       | None -> []
       | Some fields -> StringSet.elements fields)

type validated_doc_entry = {
  vdc_seq : int;
  vdc_doc : Graphql_parser.document;
  vdc_op : Graphql_parser.operation;
  vdc_cacheable_root_fields : string list;
}

type validated_doc_cache_state = {
  vdc_next_seq : int;
  vdc_entries : validated_doc_entry ValidatedDocCacheMap.t;
}

let validated_doc_cache : validated_doc_cache_state Atomic.t =
  Atomic.make { vdc_next_seq = 0; vdc_entries = ValidatedDocCacheMap.empty }

let rec cache_validated_doc (key : Validated_doc_cache_key.t) doc op
    cacheable_root_fields =
  let cur = Atomic.get validated_doc_cache in
  if ValidatedDocCacheMap.mem key cur.vdc_entries then ()
  else
    let seq = cur.vdc_next_seq in
    let with_entry =
      ValidatedDocCacheMap.add key
        {
          vdc_seq = seq;
          vdc_doc = doc;
          vdc_op = op;
          vdc_cacheable_root_fields = cacheable_root_fields;
        }
        cur.vdc_entries
    in
    let entries =
      if ValidatedDocCacheMap.cardinal with_entry <= validated_doc_cache_max_entries
      then with_entry
      else
        let victim =
          ValidatedDocCacheMap.fold
            (fun k e best ->
              if Validated_doc_cache_key.compare k key = 0 then best
              else
                match best with
                | None -> Some (k, e.vdc_seq)
                | Some (_, best_seq) when e.vdc_seq < best_seq -> Some (k, e.vdc_seq)
                | Some _ -> best)
            with_entry None
        in
        match victim with
        | None -> with_entry
        | Some (victim_k, _) -> ValidatedDocCacheMap.remove victim_k with_entry
    in
    let next = { vdc_next_seq = seq + 1; vdc_entries = entries } in
    if not (Atomic.compare_and_set validated_doc_cache cur next) then
      cache_validated_doc key doc op cacheable_root_fields

let parse_and_validate_cached ~allow_mutations ?operation_name query =
  let cacheable = String.length query <= validated_doc_cache_max_query_bytes in
  let key =
    {
      Validated_doc_cache_key.vdc_query = query;
      vdc_allow_mutations = allow_mutations;
      vdc_operation_name = operation_name;
    }
  in
  match
    if cacheable then
      ValidatedDocCacheMap.find_opt key (Atomic.get validated_doc_cache).vdc_entries
    else None
  with
  | Some entry ->
      Ok (entry.vdc_doc, entry.vdc_op, entry.vdc_cacheable_root_fields)
  | None -> (
      match parse_query_safe query with
      | Error err -> Error err
      | Ok doc -> (
          match
            Graphql_schema_meta.validate_document schema_meta ~allow_mutations
              ?operation_name doc
          with
          | Error err -> Error err
          | Ok op ->
              let cacheable_root_fields =
                if cacheable then cacheable_root_fields_of_operation doc op
                else []
              in
              if cacheable then
                cache_validated_doc key doc op cacheable_root_fields;
              Ok (doc, op, cacheable_root_fields)))

let is_small_json_within ~budget (json : Yojson.Basic.t) : bool =
  let rec go acc (v : Yojson.Basic.t) =
    if acc > budget then None
    else
      match v with
      | `Null -> Some (acc + 4)
      | `Bool b -> Some (acc + if b then 4 else 5)
      | `Int _ -> Some (acc + 20)
      | `Float _ -> Some (acc + 24)
      | `String s ->
          let slen = String.length s in
          if slen > budget then None
          else
            let n = acc + 2 + (slen * 2) in
            if n > budget then None else Some n
      | `List items -> go_list (acc + 2) items
      | `Assoc fields -> go_assoc (acc + 2) fields
  and go_list acc = function
    | [] -> if acc > budget then None else Some acc
    | item :: rest -> (
        match go acc item with
        | None -> None
        | Some next ->
            let sep = match rest with [] -> 0 | _ :: _ -> 1 in
            go_list (next + sep) rest)
  and go_assoc acc = function
    | [] -> if acc > budget then None else Some acc
    | (k, v) :: rest ->
        let klen = String.length k in
        if klen > budget then None
        else
          let after_key = acc + 3 + (klen * 2) in
          if after_key > budget then None
          else
            match go after_key v with
            | None -> None
            | Some next ->
                let sep = match rest with [] -> 0 | _ :: _ -> 1 in
                go_assoc (next + sep) rest
  in
  match go 0 json with
  | Some n when n <= budget -> true
  | Some _ | None -> false

let preencode_json_response (json : Yojson.Basic.t) : preencoded_response =
  let encode () =
    let body = Yojson.Basic.to_string json in
    let digest = Digest.string body in
    let etag = Http_server_eio.Response.weak_etag_of_digest digest in
    { body; etag; digest }
  in
  if is_small_json_within ~budget:response_preencode_inline_max_bytes json then
    encode ()
  else
    Domain_pool_ref.submit_cpu_or_inline ~name:"Graphql_api.preencode_response"
      encode

let canonical_variables_key
    (variables : (string * Graphql_parser.const_value) list) : string option =
  match variables with
  | [] -> Some ""
  | _ :: _ ->
      let buf = Buffer.create 128 in
      let fits () = Buffer.length buf <= response_cache_max_vars_bytes in
      let add_str tag s =
        let slen = String.length s in
        if slen > response_cache_max_vars_bytes - Buffer.length buf then false
        else (
          Buffer.add_char buf tag;
          Buffer.add_string buf (string_of_int slen);
          Buffer.add_char buf ':';
          Buffer.add_string buf s;
          Buffer.add_char buf ';';
          fits ())
      in
      let rec add_val (v : Graphql_parser.const_value) =
        if not (fits ()) then false
        else
          match v with
          | `Null ->
              Buffer.add_string buf "N;";
              fits ()
          | `Bool b ->
              Buffer.add_string buf (if b then "B1;" else "B0;");
              fits ()
          | `Int i ->
              Buffer.add_char buf 'I';
              Buffer.add_string buf (string_of_int i);
              Buffer.add_char buf ';';
              fits ()
          | `Float f ->
              Buffer.add_char buf 'F';
              Buffer.add_string buf (Int64.to_string (Int64.bits_of_float f));
              Buffer.add_char buf ';';
              fits ()
          | `String s -> add_str 'S' s
          | `Enum e -> add_str 'E' e
          | `List items ->
              Buffer.add_char buf 'L';
              Buffer.add_string buf (string_of_int (List.length items));
              Buffer.add_char buf '[';
              if not (fits ()) then false
              else if List.for_all add_val items then (
                Buffer.add_char buf ']';
                fits ())
              else false
          | `Assoc fields ->
              let sorted =
                List.sort (fun (k1, _) (k2, _) -> String.compare k1 k2) fields
              in
              Buffer.add_char buf 'A';
              Buffer.add_string buf (string_of_int (List.length sorted));
              Buffer.add_char buf '{';
              if not (fits ()) then false
              else if
                List.for_all (fun (k, v) -> add_str 'K' k && add_val v) sorted
              then (
                Buffer.add_char buf '}';
                fits ())
              else false
      in
      let sorted_vars =
        List.sort (fun (k1, _) (k2, _) -> String.compare k1 k2) variables
      in
      if List.for_all (fun (k, v) -> add_str 'V' k && add_val v) sorted_vars
      then Some (Buffer.contents buf)
      else None

let backing_stamp_is_live ~now = function
  | Stamp_planning { base_path; gen; entry_id } -> (
      let state = Atomic.get planning_cache in
      if state.pc_gen <> gen then false
      else
        match StringMap.find_opt base_path state.pc_entries with
        | Some entry ->
            entry.pc_entry_id = entry_id
            && now >= entry.cached_at
            && now -. entry.cached_at <= planning_cache_ttl_s
        | None -> false)
  | Stamp_workspace_memory_ledger { base_path; gen; entry_id } -> (
      let state = Atomic.get workspace_memory_ledger_cache in
      if state.wmc_gen <> gen then false
      else
        match StringMap.find_opt base_path state.wmc_entries with
        | Some entry ->
            entry.wm_entry_id = entry_id
            && is_workspace_memory_entry_live ~now entry
        | None -> false)
  | Stamp_workspace_memory_context { base_path; gen; entry_id } -> (
      let state = Atomic.get workspace_memory_context_cache in
      if state.wmc_gen <> gen then false
      else
        match StringMap.find_opt base_path state.wmc_entries with
        | Some entry ->
            entry.wm_entry_id = entry_id
            && is_workspace_memory_entry_live ~now entry
        | None -> false)
  | Stamp_harness_health { base_path; since; until; gen; entry_id } -> (
      let state = Atomic.get harness_health_cache in
      if state.hhc_gen <> gen then false
      else
        let key = { Harness_health_cache_key.base_path; since; until } in
        match HarnessHealthCacheMap.find_opt key state.hhc_entries with
        | Some entry ->
            entry.hh_entry_id = entry_id
            && is_harness_health_entry_live ~now entry
        | None -> false)

module Response_cache_key = struct
  type t = {
    rc_base_path : string;
    rc_query : string;
    rc_operation_name : string option;
    rc_variables_key : string;
  }

  let compare a b =
    match String.compare a.rc_base_path b.rc_base_path with
    | 0 -> (
        match
          Option.compare String.compare a.rc_operation_name b.rc_operation_name
        with
        | 0 -> (
            match String.compare a.rc_variables_key b.rc_variables_key with
            | 0 -> String.compare a.rc_query b.rc_query
            | c -> c)
        | c -> c)
    | c -> c
end

module ResponseCacheMap = Map.Make (Response_cache_key)

type response_cache_entry = {
  rce_seq : int;
  rce_stamps : backing_cache_stamp list;
  rce_preencoded : preencoded_response;
  rce_bytes : int;
}

type response_cache_state = {
  rcs_next_seq : int;
  rcs_entries : response_cache_entry ResponseCacheMap.t;
}

let response_cache : response_cache_state Atomic.t =
  Atomic.make { rcs_next_seq = 0; rcs_entries = ResponseCacheMap.empty }

let response_cache_hits : int Atomic.t = Atomic.make 0

let lookup_response_cache_entry ~now (key : Response_cache_key.t) :
    preencoded_response option =
  match ResponseCacheMap.find_opt key (Atomic.get response_cache).rcs_entries with
  | Some entry when List.for_all (backing_stamp_is_live ~now) entry.rce_stamps
    ->
      Some entry.rce_preencoded
  | Some _ | None -> None

let rec store_response_cache_entry ~now (key : Response_cache_key.t)
    ~(stamps : backing_cache_stamp list) ~(preencoded : preencoded_response) =
  let entry_bytes = String.length preencoded.body in
  if
    entry_bytes > response_cache_max_entry_bytes
    || entry_bytes > response_cache_max_total_bytes
    || not (List.for_all (backing_stamp_is_live ~now) stamps)
  then ()
  else
    let cur = Atomic.get response_cache in
    let live_entries, live_bytes =
      ResponseCacheMap.fold
        (fun k e (acc_map, acc_bytes) ->
          if
            Response_cache_key.compare k key <> 0
            && List.for_all (backing_stamp_is_live ~now) e.rce_stamps
          then (ResponseCacheMap.add k e acc_map, acc_bytes + e.rce_bytes)
          else (acc_map, acc_bytes))
        cur.rcs_entries (ResponseCacheMap.empty, 0)
    in
    let rec evict_to_fit map bytes =
      if
        ResponseCacheMap.cardinal map < response_cache_max_entries
        && bytes + entry_bytes <= response_cache_max_total_bytes
      then (map, bytes)
      else
        let victim =
          ResponseCacheMap.fold
            (fun k e best ->
              match best with
              | None -> Some (k, e)
              | Some (_, best_e) when e.rce_seq < best_e.rce_seq -> Some (k, e)
              | Some _ -> best)
            map None
        in
        match victim with
        | None -> (map, bytes)
        | Some (victim_k, victim_e) ->
            evict_to_fit
              (ResponseCacheMap.remove victim_k map)
              (bytes - victim_e.rce_bytes)
    in
    let fitted_entries, _fitted_bytes = evict_to_fit live_entries live_bytes in
    let seq = cur.rcs_next_seq in
    let entry =
      {
        rce_seq = seq;
        rce_stamps = stamps;
        rce_preencoded = preencoded;
        rce_bytes = entry_bytes;
      }
    in
    let next =
      {
        rcs_next_seq = seq + 1;
        rcs_entries = ResponseCacheMap.add key entry fitted_entries;
      }
    in
    if not (Atomic.compare_and_set response_cache cur next) then
      store_response_cache_entry ~now:(Time_compat.now ()) key ~stamps ~preencoded

let inspect_graphql_json (json : Yojson.Basic.t) : bool * bool =
  match json with
  | `Assoc fields ->
      let has_data = List.mem_assoc "data" fields in
      let has_errors =
        match List.assoc_opt "errors" fields with
        | Some (`List (_ :: _)) -> true
        | Some
            (`List [] | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Null | `String _)
        | None ->
            false
      in
      (has_data, has_errors)
  | `Bool _ | `Float _ | `Int _ | `List _ | `Null | `String _ -> (false, true)

let error_http_response status message : http_response =
  {
    http_status = status;
    http_payload = Response_error_body (graphql_error message);
    has_data = false;
    has_errors = true;
  }

let handle_query_http ~config ~caller ?read_cache_stats ?keeper_costs ?runtime_probe
    ?tool_series ?models_metrics ?reads_keeper
    ?board_reader ?authz_state ?observer_instance_id ?(allow_mutations = true) ?variables_json ?operation_name ~query () :
    http_response =
  let operation_name = normalize_operation_name operation_name in
  match parse_raw_variables variables_json with
  | Error msg -> error_http_response `Bad_request msg
  | Ok raw_vars ->
      (match parse_and_validate_cached ~allow_mutations ?operation_name query with
       | Error err -> error_http_response `Bad_request err
       | Ok (doc, op, cacheable_root_fields) ->
           (match
              Graphql_schema_meta.validate_variables schema_meta op
                raw_vars
            with
            | Error err -> error_http_response `OK err
            | Ok variables ->
                (* Always authorize every selected root field per caller before
                   consulting the response cache. Any denied caller falls
                   through to normal execution so error formatting and
                   skipped-field semantics stay identical. *)
                let response_cache_key =
                  match cacheable_root_fields with
                  | [] -> None
                  | _ :: _ ->
                      let authorized_all =
                        List.for_all
                          (fun field ->
                            match
                              authorize_caller_entry caller ~parent:"Query"
                                ~field
                            with
                            | Ok () -> true
                            | Error _ -> false)
                          cacheable_root_fields
                      in
                      if not authorized_all then None
                      else
                        Option.map
                          (fun rc_variables_key ->
                            {
                              Response_cache_key.rc_base_path =
                                config.Workspace_utils.base_path;
                              rc_query = query;
                              rc_operation_name = operation_name;
                              rc_variables_key;
                            })
                          (canonical_variables_key variables)
                in
                let cached_hit =
                  match response_cache_key with
                  | None -> None
                  | Some key ->
                      lookup_response_cache_entry ~now:(Time_compat.now ()) key
                in
                (match cached_hit with
                 | Some preencoded ->
                     Atomic.incr response_cache_hits;
                     {
                       http_status = `OK;
                       http_payload = Response_preencoded preencoded;
                       has_data = true;
                       has_errors = false;
                     }
                 | None ->
                     let ctx =
                       make_live_ctx ~config ~caller ?read_cache_stats
                         ?keeper_costs ?runtime_probe ?tool_series
                         ?models_metrics ?reads_keeper ?board_reader
                         ?authz_state ?observer_instance_id ()
                     in
                     let result =
                       match variables with
                       | [] -> Schema.execute schema ctx ?operation_name doc
                       | vars ->
                           Schema.execute schema ctx ~variables:vars
                             ?operation_name doc
                     in
                     (match result with
                      | Ok (`Response json) ->
                          let has_data, has_errors = inspect_graphql_json json in
                          let http_payload =
                            match (response_cache_key, ctx) with
                            | Some key, Live live
                              when has_data
                                   && not has_errors
                                   && not !(live.response_cache_taint) -> (
                                match !(live.response_cache_stamps) with
                                | [] -> Response_json json
                                | stamps ->
                                    let preencoded =
                                      preencode_json_response json
                                    in
                                    store_response_cache_entry
                                      ~now:(Time_compat.now ()) key ~stamps
                                      ~preencoded;
                                    Response_preencoded preencoded)
                            | (None | Some _), (Live _ | Introspection_only) ->
                                Response_json json
                          in
                          {
                            http_status = `OK;
                            http_payload;
                            has_data;
                            has_errors;
                          }
                      | Ok (`Stream _) ->
                          error_http_response `Bad_request
                            "Subscriptions are not supported"
                      | Error err_json ->
                          let has_data, _ = inspect_graphql_json err_json in
                          {
                            http_status = `OK;
                            http_payload = Response_json err_json;
                            has_data;
                            has_errors = true;
                          }))))

let response_of_http (r : http_response) : response =
  let body =
    match r.http_payload with
    | Response_error_body s -> s
    | Response_json json -> Yojson.Basic.to_string json
    | Response_preencoded p -> p.body
  in
  { status = r.http_status; body }

let handle_query ~config ~caller ?read_cache_stats ?keeper_costs ?runtime_probe
    ?tool_series ?models_metrics ?reads_keeper
    ?board_reader ?authz_state ?observer_instance_id ?allow_mutations ?variables_json ?operation_name ~query () :
    response =
  handle_query_http ~config ~caller ?read_cache_stats ?keeper_costs ?runtime_probe
    ?tool_series ?models_metrics ?reads_keeper
    ?board_reader ?authz_state ?observer_instance_id ?allow_mutations ?variables_json ?operation_name ~query ()
  |> response_of_http

let handle_request_http ~config ~caller ?read_cache_stats ?keeper_costs
    ?runtime_probe ?tool_series ?models_metrics ?reads_keeper
    ?board_reader ?authz_state ?observer_instance_id body_str :
    http_response =
  match Safe_ops.parse_json_safe ~context:"graphql" body_str with
  | Error msg -> error_http_response `Bad_request msg
  | Ok (`Assoc fields) ->
      (match List.assoc_opt "query" fields with
       | None | Some `Null ->
           error_http_response `Bad_request "Missing query field"
       | Some (`String query) ->
           let op_name_res =
             match List.assoc_opt "operationName" fields with
             | None | Some `Null -> Ok None
             | Some (`String s) -> Ok (Some s)
             | Some _ ->
                 Error "Field \"operationName\" must be a string or null"
           in
           let ext_res =
             match List.assoc_opt "extensions" fields with
             | None | Some `Null | Some (`Assoc _) -> Ok ()
             | Some _ ->
                 Error "Field \"extensions\" must be a JSON object or null"
           in
           (match op_name_res, ext_res with
            | Error msg, (Ok () | Error _) | Ok _, Error msg ->
                error_http_response `Bad_request msg
            | Ok operation_name, Ok () ->
                let variables_json = List.assoc_opt "variables" fields in
                handle_query_http ~config ~caller ?read_cache_stats ?keeper_costs
                  ?runtime_probe ?tool_series ?models_metrics ?reads_keeper ?board_reader ?authz_state ?observer_instance_id ~allow_mutations:true ?variables_json ?operation_name ~query
                  ())
       | Some _ ->
           error_http_response `Bad_request "Field \"query\" must be a string")
  | Ok _ ->
      error_http_response `Bad_request "Request body must be a JSON object"

let handle_request ~config ~caller ?read_cache_stats ?keeper_costs
    ?runtime_probe ?tool_series ?models_metrics ?reads_keeper
    ?board_reader ?authz_state ?observer_instance_id body_str :
    response =
  handle_request_http ~config ~caller ?read_cache_stats ?keeper_costs
    ?runtime_probe ?tool_series ?models_metrics ?reads_keeper
    ?board_reader ?authz_state ?observer_instance_id body_str
  |> response_of_http

module For_testing = struct
  let with_memo_load_observer fn f =
    let prev = Atomic.exchange memo_load_observer (Some fn) in
    Fun.protect ~finally:(fun () -> Atomic.set memo_load_observer prev) f

  let response_cache_hit_count () = Atomic.get response_cache_hits

  let rec clear_response_cache () =
    let cur = Atomic.get response_cache in
    let next =
      { rcs_next_seq = cur.rcs_next_seq; rcs_entries = ResponseCacheMap.empty }
    in
    if not (Atomic.compare_and_set response_cache cur next) then
      clear_response_cache ()
end
