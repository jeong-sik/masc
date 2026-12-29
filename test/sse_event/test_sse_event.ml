(* The agent_failed payload is encoded by the atd-generated writer. The
   baseline spells the field order out by hand, so an atd change that renames
   or reorders a field fails here. *)

let baseline_agent_failed ~agent_name ~task_id ~elapsed_s ~error_fields =
  `Assoc
    ([ "agent_name", `String agent_name
     ; "task_id", `String task_id
     ; "elapsed_s", `Float elapsed_s
     ]
     @ error_fields)
;;

let agent_failed_error : string =
  "HookExecutionFailed { hook_name = post_tool_use }"

let agent_failed_error_domain : string = "agent"
let agent_failed_error_code : string = "hook_execution_failed"
let agent_failed_error_retryable : bool = false

let agent_failed_error_detail : Yojson.Safe.t =
  `Assoc
    [ "variant", `String "hook_execution_failed"
    ; "hook_name", `String "post_tool_use"
    ; "stage", `String "execute"
    ]
;;

let agent_failed_error_fields_sample : (string * Yojson.Safe.t) list =
  [ "error", `String agent_failed_error
  ; "error_domain", `String agent_failed_error_domain
  ; "error_code", `String agent_failed_error_code
  ; "error_retryable", `Bool agent_failed_error_retryable
  ; "error_detail", agent_failed_error_detail
  ]
;;

let test_agent_failed_payload_byte_equal () =
  let baseline =
    Yojson.Safe.to_string
      (baseline_agent_failed
         ~agent_name:"alpha"
         ~task_id:"task_42"
         ~elapsed_s:3.5
         ~error_fields:agent_failed_error_fields_sample)
  in
  let typed =
    Yojson.Safe.to_string
      (Sse_event.agent_failed_payload
         ~agent_name:"alpha"
         ~task_id:"task_42"
         ~elapsed_s:3.5
         ~error:agent_failed_error
         ~error_domain:agent_failed_error_domain
         ~error_code:agent_failed_error_code
         ~error_retryable:agent_failed_error_retryable
         ~error_detail:agent_failed_error_detail)
  in
  Alcotest.(check string) "agent_failed typed == baseline" baseline typed
;;

let test_dashboard_observation_roundtrip () =
  let scopes : Sse_event.Types.dashboard_observation_scope list =
    [ `Workspace; `Keeper "piano"
    ; `Operation { keeper_name = "piano"; operation_id = "original-operation" }
    ; `Artifact "artifact-0123456789abcdef0123456789abcdef"
    ]
  in
  List.iter (fun scope ->
    let topic : Sse_event.Types.dashboard_observation_topic =
      match scope with
      | `Artifact _ -> `Artifact_draft
      | `Workspace | `Keeper _ | `Operation _ -> `Chat_operation
    in
    let payload : Sse_event.Types.dashboard_observation_changed_payload =
      { topic; scope }
    in
    let wire = Sse_event.dashboard_observation_changed_payload_to_json payload in
    match Sse_event.dashboard_observation_changed_payload_of_json wire with
    | Ok decoded -> Alcotest.(check bool) "scope and original operation survive" true
        (decoded = payload)
    | Error detail -> Alcotest.fail detail) scopes
;;

let test_dashboard_observation_rejects_invalid_authority () =
  let invalid =
    [ {|{"topic":"future_topic","scope":"workspace"}|}
    ; {|{"topic":"chat_operation","scope":["keeper",""]}|}
    ; {|{"topic":"chat_operation","scope":["operation",{"keeper_name":"piano","operation_id":" "}]}|}
    ; {|{"topic":"chat_operation","scope":["operation",{"operation_id":"original-operation"}]}|}
    ; {|{"topic":"chat_operation","scope":"future_scope"}|}
    ; {|{"topic":"artifact_draft","scope":["artifact",""]}|}
    ]
  in
  List.iter (fun wire ->
    let decoded = Sse_event.dashboard_observation_changed_payload_of_json
      (Yojson.Safe.from_string wire) in
    Alcotest.(check bool) "invalid authority cannot become an invalidation" true
      (Result.is_error decoded)) invalid
;;

module Runs = Sse_event.Internal_agent_runs

(* The run-registry frame is spelled out by hand, so a renamed type, field or
   registry word fails here. [registry_word] names every registry: one added
   to the type stops this file compiling until its word is written down. *)
let registry_word = function
  | Runs.Verification -> "verification"
  | Runs.Goal_verification -> "goal_verification"
  | Runs.Exact_lane -> "exact_lane"
;;

let every_registry = [ Runs.Verification; Runs.Goal_verification; Runs.Exact_lane ]

let test_internal_agent_runs_frame () =
  List.iter
    (fun registry ->
       let spelled =
         `Assoc
           [ "type", `String "internal_agent_runs_changed"
           ; "registry", `String (registry_word registry)
           ]
       in
       Alcotest.(check string)
         "frame"
         (Yojson.Safe.to_string spelled)
         (Yojson.Safe.to_string (Runs.to_json registry)))
    every_registry
;;

let test_internal_agent_runs_registry_reads_back () =
  List.iter
    (fun registry ->
       Alcotest.(check bool)
         "written word reads back"
         true
         (Runs.registry_of_wire (registry_word registry) = Some registry))
    every_registry;
  Alcotest.(check bool) "unknown word" true (Runs.registry_of_wire "elsewhere" = None)
;;

module Dataset = Sse_event.Workspace_dataset

(* Every name a workspace_dataset_changed frame carries, spelled out by hand,
   so a changed spelling fails here. *)
let dataset_names : (Dataset.kind * string) list =
  [ `Repositories, "repositories"
  ; `Candle_ledger, "candle_ledger"
  ; `Candle_shop_receipts, "candle_shop_receipts"
  ; `Backlog, "backlog"
  ; `Verification_requests, "verification_requests"
  ; `Keeper_metrics, "keeper_metrics"
  ; `Harness_verdicts, "harness_verdicts"
  ; `Goals, "goals"
  ; `Runtime_config, "runtime_config"
  ; `Keeper_oauth_attempts, "keeper_oauth_attempts"
  ; `Clients, "clients"
  ; `Account_emails, "account_emails"
  ; `Provider_usage, "provider_usage"
  ; `Provider_standing, "provider_standing"
  ; `Runtime_alerts, "runtime_alerts"
  ; `Keeper_costs, "keeper_costs"
  ; `Runtime_metrics, "runtime_metrics"
  ; `Machine_live, "machine_live"
  ; `Memory_health, "memory_health"
  ; `Memory_sources, "memory_sources"
  ; `World_memory, "world_memory"
  ; `Play_seats, "play_seats"
  ; `Play_room, "play_room"
  ; `Lane_addons, "lane_addons"
  ; `Lane_addon_declarations, "lane_addon_declarations"
  ; `Browser_observation, "browser_observation"
  ; `Patchbay, "patchbay"
  ; `Dashboard_observation, "dashboard_observation"
  ]
;;

(* A kind added to the type and not named in this match stops this file
   compiling, which is the cue to add its name to [dataset_names]. *)
let _ : Dataset.kind -> unit = function
  | `Repositories
  | `Candle_ledger
  | `Candle_shop_receipts
  | `Backlog
  | `Verification_requests
  | `Keeper_metrics
  | `Harness_verdicts
  | `Goals
  | `Runtime_config
  | `Keeper_oauth_attempts
  | `Clients
  | `Account_emails
  | `Provider_usage
  | `Provider_standing
  | `Runtime_alerts
  | `Keeper_costs
  | `Runtime_metrics
  | `Machine_live
  | `Memory_health
  | `Memory_sources
  | `World_memory
  | `Play_seats
  | `Play_room
  | `Lane_addons
  | `Lane_addon_declarations
  | `Browser_observation
  | `Patchbay
  | `Dashboard_observation -> ()
;;

let test_workspace_dataset_names () =
  List.iter
    (fun (kind, name) ->
       Alcotest.(check string) "name written" name (Dataset.kind_to_wire kind);
       Alcotest.(check bool)
         "name read back"
         true
         (Dataset.kind_of_wire name = Some kind))
    dataset_names;
  Alcotest.(check bool) "unknown name" true (Dataset.kind_of_wire "elsewhere" = None)
;;

let () =
  Alcotest.run
    "sse_event"
    [ ( "agent_failed"
      , [ Alcotest.test_case "payload field order" `Quick
            test_agent_failed_payload_byte_equal
        ] )
    ; ( "dashboard observation"
      , [ Alcotest.test_case "scope roundtrip" `Quick
            test_dashboard_observation_roundtrip
        ; Alcotest.test_case "reject invalid authority" `Quick
            test_dashboard_observation_rejects_invalid_authority
        ] )
    ; ( "internal agent runs"
      , [ Alcotest.test_case "frame" `Quick test_internal_agent_runs_frame
        ; Alcotest.test_case "registry reads back" `Quick
            test_internal_agent_runs_registry_reads_back
        ] )
    ; ( "workspace dataset"
      , [ Alcotest.test_case "names" `Quick test_workspace_dataset_names ] )
    ]
;;
