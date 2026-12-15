module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Mdp = Memory_diff_projection
module Csp = Config_schema_projection
module Cfk = Shared_types.Config_field_kind

type authorized =
  { config : Workspace.config
  ; operator_id : string
  ; reads_keeper : (string -> bool) option
  }

let trim_nonblank = function
  | None -> None
  | Some s ->
    let t = String.trim s in
    if String.equal t "" then None else Some t
;;

(* ------------------------------------------------------------------------- *)
(* Closed enums (pure OCaml types; Schema.enum bindings live in make_fields) *)
(* ------------------------------------------------------------------------- *)

type memory_diff_scope_arg =
  | Mds_world
  | Mds_keeper
[@@deriving enumerate]

let memory_diff_scope_arg_name = function
  | Mds_world -> "WORLD"
  | Mds_keeper -> "KEEPER"
;;

let all_memory_diff_windows = [ Mdp.Window_24h; Mdp.Window_7d; Mdp.Window_30d ]

let memory_diff_window_name = function
  | Mdp.Window_24h -> "WINDOW_24H"
  | Mdp.Window_7d -> "WINDOW_7D"
  | Mdp.Window_30d -> "WINDOW_30D"
;;

let all_retrieval_heat_tiers =
  [ Mdp.Heat_hot; Mdp.Heat_warm; Mdp.Heat_cold; Mdp.Heat_never ]
;;

let retrieval_heat_tier_name = function
  | Mdp.Heat_hot -> "HOT"
  | Mdp.Heat_warm -> "WARM"
  | Mdp.Heat_cold -> "COLD"
  | Mdp.Heat_never -> "NEVER_RETRIEVED"
;;

let all_world_diff_ops =
  [ Mdp.World_op_added
  ; Mdp.World_op_updated
  ; Mdp.World_op_retracted
  ; Mdp.World_op_edge_added
  ; Mdp.World_op_index_upserted
  ; Mdp.World_op_digest_committed
  ]
;;

let world_diff_op_name = function
  | Mdp.World_op_added -> "ADDED"
  | Mdp.World_op_updated -> "UPDATED"
  | Mdp.World_op_retracted -> "RETRACTED"
  | Mdp.World_op_edge_added -> "EDGE_ADDED"
  | Mdp.World_op_index_upserted -> "INDEX_UPSERTED"
  | Mdp.World_op_digest_committed -> "DIGEST_COMMITTED"
;;

let all_coverage_statuses = [ Mdp.Coverage_complete; Mdp.Coverage_partial ]

let coverage_status_name = function
  | Mdp.Coverage_complete -> "COMPLETE"
  | Mdp.Coverage_partial -> "PARTIAL"
;;

let all_limit_causes =
  [ Mdp.Cause_live_rows
  ; Mdp.Cause_live_bytes
  ; Mdp.Cause_archive_rows
  ; Mdp.Cause_archive_bytes
  ; Mdp.Cause_result_rows
  ; Mdp.Cause_result_bytes
  ]
;;

let limit_cause_name = function
  | Mdp.Cause_live_rows -> "LIVE_ROWS"
  | Mdp.Cause_live_bytes -> "LIVE_BYTES"
  | Mdp.Cause_archive_rows -> "ARCHIVE_ROWS"
  | Mdp.Cause_archive_bytes -> "ARCHIVE_BYTES"
  | Mdp.Cause_result_rows -> "RESULT_ROWS"
  | Mdp.Cause_result_bytes -> "RESULT_BYTES"
;;

let all_diff_relations =
  [ Librarian_history_diff.Revision
  ; Librarian_history_diff.Program_revision
  ; Librarian_history_diff.Program_absorption
  ]
;;

let diff_relation_name = function
  | Librarian_history_diff.Revision -> "REVISION"
  | Librarian_history_diff.Program_revision -> "PROGRAM_REVISION"
  | Librarian_history_diff.Program_absorption -> "PROGRAM_ABSORPTION"
;;

let all_diff_body_sources =
  [ Librarian_history_diff.Same_commit
  ; Librarian_history_diff.Held_before
  ; Librarian_history_diff.Current_snapshot
  ; Librarian_history_diff.Archived_fact
  ]
;;

let diff_body_source_name = function
  | Librarian_history_diff.Same_commit -> "SAME_COMMIT"
  | Librarian_history_diff.Held_before -> "HELD_BEFORE"
  | Librarian_history_diff.Current_snapshot -> "CURRENT_SNAPSHOT"
  | Librarian_history_diff.Archived_fact -> "ARCHIVED_FACT"
;;

let all_writer_acts =
  [ Keeper_memory_writer_health.Act_resume
  ; Keeper_memory_writer_health.Act_adopt
  ; Keeper_memory_writer_health.Act_restart_reading
  ; Keeper_memory_writer_health.Act_skip_item
  ; Keeper_memory_writer_health.Act_skip_line
  ]
;;

let writer_act_name = function
  | Keeper_memory_writer_health.Act_resume -> "RESUME"
  | Keeper_memory_writer_health.Act_adopt -> "ADOPT"
  | Keeper_memory_writer_health.Act_restart_reading -> "RESTART_READING"
  | Keeper_memory_writer_health.Act_skip_item -> "SKIP_ITEM"
  | Keeper_memory_writer_health.Act_skip_line -> "SKIP_LINE"
;;

type writer_state_enum =
  | Kws_booting
  | Kws_retired
  | Kws_idle
  | Kws_asking
  | Kws_resting
  | Kws_refused_at_bottom
  | Kws_stopped
[@@deriving enumerate]

let writer_state_name = function
  | Kws_booting -> "BOOTING"
  | Kws_retired -> "RETIRED"
  | Kws_idle -> "IDLE"
  | Kws_asking -> "ASKING"
  | Kws_resting -> "RESTING"
  | Kws_refused_at_bottom -> "REFUSED_AT_BOTTOM"
  | Kws_stopped -> "STOPPED"
;;

let classify_writer_state = function
  | Keeper_memory_writer_health.State_booting -> Kws_booting, None
  | Keeper_memory_writer_health.State_retired -> Kws_retired, None
  | Keeper_memory_writer_health.State_idle -> Kws_idle, None
  | Keeper_memory_writer_health.State_asking -> Kws_asking, None
  | Keeper_memory_writer_health.State_resting -> Kws_resting, None
  | Keeper_memory_writer_health.State_refused_at_bottom -> Kws_refused_at_bottom, None
  | Keeper_memory_writer_health.State_stopped reason -> Kws_stopped, Some reason
;;

type snapshot_kind_enum =
  | Ksk_present
  | Ksk_absent
  | Ksk_not_a_snapshot_file
  | Ksk_not_read
[@@deriving enumerate]

let snapshot_kind_name = function
  | Ksk_present -> "PRESENT"
  | Ksk_absent -> "ABSENT"
  | Ksk_not_a_snapshot_file -> "NOT_A_SNAPSHOT_FILE"
  | Ksk_not_read -> "NOT_READ"
;;

let classify_snapshot_file = function
  | Keeper_memory_writer_health.Snapshot_present _ -> Ksk_present
  | Keeper_memory_writer_health.Snapshot_fault Librarian_snapshot_fault.Absent -> Ksk_absent
  | Keeper_memory_writer_health.Snapshot_fault Librarian_snapshot_fault.Not_a_snapshot_file ->
    Ksk_not_a_snapshot_file
  | Keeper_memory_writer_health.Snapshot_fault Librarian_snapshot_fault.Not_read ->
    Ksk_not_read
;;

type confirmation_authority_kind_enum =
  | Cak_system_llm_agent
  | Cak_human_operator
[@@deriving enumerate]

let confirmation_authority_kind_name = function
  | Cak_system_llm_agent -> "SYSTEM_LLM_AGENT"
  | Cak_human_operator -> "HUMAN_OPERATOR"
;;

type confirmation_verdict_outcome_enum =
  | Cvo_proven
  | Cvo_refuted
[@@deriving enumerate]

let confirmation_verdict_outcome_name = function
  | Cvo_proven -> "PROVEN"
  | Cvo_refuted -> "REFUTED"
;;

let config_category_kind_name = function
  | Csp.Cat_runtime_providers -> "RUNTIME_PROVIDERS"
  | Csp.Cat_routing_failover -> "ROUTING_FAILOVER"
  | Csp.Cat_keepers_autonomy -> "KEEPERS_AUTONOMY"
  | Csp.Cat_sandbox_infra -> "SANDBOX_INFRA"
  | Csp.Cat_memory_knowledge -> "MEMORY_KNOWLEDGE"
  | Csp.Cat_economy_connectors -> "ECONOMY_CONNECTORS"
  | Csp.Cat_observability_ops -> "OBSERVABILITY_OPS"
;;

type config_field_type_enum =
  | Cft_boolean
  | Cft_integer
  | Cft_float
  | Cft_string
  | Cft_text
  | Cft_enum
  | Cft_runtime_target
  | Cft_string_list
  | Cft_structured
  | Cft_secret
[@@deriving enumerate]

let config_field_type_name = function
  | Cft_boolean -> "BOOLEAN"
  | Cft_integer -> "INTEGER"
  | Cft_float -> "FLOAT"
  | Cft_string -> "STRING"
  | Cft_text -> "TEXT"
  | Cft_enum -> "ENUM"
  | Cft_runtime_target -> "RUNTIME_TARGET"
  | Cft_string_list -> "STRING_LIST"
  | Cft_structured -> "STRUCTURED"
  | Cft_secret -> "SECRET"
;;

let config_field_type_of_kind = function
  | Cfk.Boolean -> Cft_boolean
  | Cfk.Integer _ -> Cft_integer
  | Cfk.Float _ -> Cft_float
  | Cfk.Line -> Cft_string
  | Cfk.Text -> Cft_text
  | Cfk.Enum _ -> Cft_enum
  | Cfk.Runtime_target _ -> Cft_runtime_target
  | Cfk.String_list -> Cft_string_list
  | Cfk.Structured -> Cft_structured
  | Cfk.Secret -> Cft_secret
;;

let all_config_provenances =
  [ Csp.Prov_default
  ; Csp.Prov_global
  ; Csp.Prov_project
  ; Csp.Prov_keeper
  ; Csp.Prov_env_override
  ]
;;

let config_provenance_name = function
  | Csp.Prov_default -> "DEFAULT"
  | Csp.Prov_global -> "GLOBAL"
  | Csp.Prov_project -> "PROJECT"
  | Csp.Prov_keeper -> "KEEPER"
  | Csp.Prov_env_override -> "ENV_OVERRIDE"
;;

let all_config_reload_scopes = [ Csp.Hot_reload; Csp.Next_turn; Csp.Restart_required ]

let config_reload_scope_name = function
  | Csp.Hot_reload -> "HOT_RELOAD"
  | Csp.Next_turn -> "NEXT_TURN"
  | Csp.Restart_required -> "RESTART_REQUIRED"
;;

let all_task_history_sources = [ Task.History_page.Activity; Task.History_page.Audit ]

let task_history_source_name = function
  | Task.History_page.Activity -> "ACTIVITY"
  | Task.History_page.Audit -> "AUDIT"
;;

let all_task_history_source_states =
  [ Task.History_page.Observed; Task.History_page.Not_created ]
;;

let task_history_source_state_name = function
  | Task.History_page.Observed -> "OBSERVED"
  | Task.History_page.Not_created -> "NOT_CREATED"
;;

type task_deletion_cleanup_enum =
  | Tdcs_required
  | Tdcs_verified
[@@deriving enumerate]

let task_deletion_cleanup_name = function
  | Tdcs_required -> "REQUIRED"
  | Tdcs_verified -> "VERIFIED"
;;

(* ------------------------------------------------------------------------- *)
(* View records for GraphQL projections                                      *)
(* ------------------------------------------------------------------------- *)

type heat_complete_view =
  { hc_hot : int
  ; hc_warm : int
  ; hc_cold : int
  ; hc_never_retrieved : int
  ; hc_total_events : int
  ; hc_unreadable_event_lines : int
  }

type heat_incomplete_view =
  { hi_inventory_unavailable : bool
  ; hi_failed_event_sources : int
  ; hi_failed_snapshots : int
  ; hi_unreadable_event_lines : int
  }

type confirmation_pending_view =
  { cp_request_id : string
  ; cp_requested_at : string
  ; cp_criterion_revision : string
  }

type confirmation_refuted_view =
  { cr_verdict : Goal_verification.verdict
  ; cr_reason : string
  }

type confirmation_human_confirmed_view =
  { chc_verdict : Goal_verification.verdict
  ; chc_operator_id : string
  ; chc_confirmed_at : string
  }

type confirmation_stale_view =
  { cs_historical_state : string
  ; cs_historical_verdict : Goal_verification.verdict option
  ; cs_historical_request_id : string option
  ; cs_historical_requested_at : string option
  ; cs_historical_operator_id : string option
  ; cs_historical_confirmed_at : string option
  }

type confirmation_verification_view =
  { cv_goal : Goal_store.goal
  ; cv_record : Goal_verification.record
  }

type confirmation_ready_view =
  { c_inspection_operator_id : string
  ; c_runtime_instance_id : string
  ; c_goal : Goal_store.goal
  ; c_verification : confirmation_verification_view option
  }

type config_int_range_view =
  { cir_min_inclusive : int option
  ; cir_max_inclusive : int option
  }

type config_float_range_view =
  { cfr_min_inclusive : float option
  ; cfr_min_exclusive : float option
  ; cfr_max_inclusive : float option
  }

type config_secret_value_view =
  { csv_configured : bool
  ; csv_masked : string
  ; csv_source : string
  }

type task_history_event_view =
  { the_source : Task.History_page.source
  ; the_file : string
  ; the_offset : int
  ; the_event_json : string
  }

type task_history_invalid_event_view =
  { thie_detail : string
  ; thie_file : string
  ; thie_offset : int
  }

type task_history_invalid_layout_view =
  { thil_detail : string
  ; thil_entry : string
  }

type task_inspection_found_view =
  { tif_task_id : string
  ; tif_task : Masc_domain.task
  }

type task_inspection_deletion_view =
  { tid_task_id : string
  ; tid_deletion_id : string
  ; tid_requested_at : string
  ; tid_cleanup : task_deletion_cleanup_enum
  }

(* ------------------------------------------------------------------------- *)
(* Domain logic helpers                                                      *)
(* ------------------------------------------------------------------------- *)

let parse_memory_diff_args ~reads_keeper ~scope ~keeper ~window ~from_rev ~to_rev =
  let open Result.Syntax in
  let* parsed_scope =
    match scope, trim_nonblank keeper with
    | Mds_world, None -> Ok Mdp.Scope_world
    | Mds_world, Some _ ->
      Error (Gql_field_error.Failed "keeper parameter is not valid when scope=WORLD")
    | Mds_keeper, None ->
      Error (Gql_field_error.Failed "keeper parameter is required when scope=KEEPER")
    | Mds_keeper, Some k ->
      if not (Keeper_config.validate_name k)
      then Error (Gql_field_error.Failed (Printf.sprintf "invalid keeper name %S" k))
      else (
        match reads_keeper with
        | None ->
          Error (Gql_field_error.Failed "Keeper read judge is not configured")
        | Some judge ->
          if judge k
          then Ok (Mdp.Scope_keeper k)
          else
            Error
              (Gql_field_error.Forbidden
                 (Printf.sprintf "caller may not read keeper %S" k)))
  in
  let* parsed_range =
    match window, from_rev, to_rev with
    | None, None, None -> Ok (Mdp.Range_window Mdp.Window_24h)
    | Some w, None, None -> Ok (Mdp.Range_window w)
    | Some _, (Some _ | None), Some _ | Some _, Some _, None ->
      Error (Gql_field_error.Failed "cannot combine window with fromRev/toRev")
    | None, None, Some _ ->
      Error (Gql_field_error.Failed "fromRev is required when toRev is specified")
    | None, Some from_v, to_v_opt ->
      if from_v < 0
      then Error (Gql_field_error.Failed "fromRev must be a non-negative integer")
      else (
        match to_v_opt with
        | None -> Ok (Mdp.Range_revs { from_rev = from_v; to_rev = None })
        | Some to_v ->
          if to_v < 0
          then Error (Gql_field_error.Failed "toRev must be a non-negative integer")
          else if to_v < from_v
          then
            Error
              (Gql_field_error.Failed
                 "toRev must be greater than or equal to fromRev")
          else Ok (Mdp.Range_revs { from_rev = from_v; to_rev = Some to_v }))
  in
  Ok (parsed_scope, parsed_range)
;;

type goal_confirmation_outcome =
  | Gco_ready of confirmation_ready_view
  | Gco_rejected of string
  | Gco_invalid_workspace of string
  | Gco_workspace_mismatch of string
  | Gco_store_unavailable of Goal_store.unavailable
  | Gco_proof_backend_unavailable of Goal_verification.authority_backend_error

let confirmation_outcome_of_write_error (error : Goal_store.write_error) =
  match error with
  | Goal_store.Store_unavailable unavailable -> Gco_store_unavailable unavailable
  | ( Goal_store.Goal_not_found _
    | Goal_store.Goal_identity_ambiguous _
    | Goal_store.Rejected _
    | Goal_store.Persist_failed _ ) as err ->
    Gco_rejected (Goal_store.write_error_to_string err)
;;

let read_goal_confirmation ~(config : Workspace.config) ~operator_id ~goal_id
    ~expected_base_path ~expected_masc_root =
  let ws_check =
    match expected_base_path, expected_masc_root with
    | None, None -> Ok ()
    | Some _, None | None, Some _ ->
      Error
        (Gco_invalid_workspace
           "expected_base_path and expected_masc_root must each occur once")
    | Some base, Some root ->
      let args =
        `Assoc
          [ ( "expected_workspace"
            , `Assoc [ "base_path", `String base; "masc_root", `String root ] )
          ]
      in
      (match Workspace.validate_expected_workspace ~config args with
       | Ok _ -> Ok ()
       | Error Workspace.Invalid_workspace_precondition ->
         Error
           (Gco_invalid_workspace
              "expected_base_path and expected_masc_root must each occur once")
       | Error Workspace.Workspace_precondition_failed ->
         Error (Gco_workspace_mismatch "workspace precondition failed"))
  in
  match ws_check with
  | Error outcome -> outcome
  | Ok () ->
    let trimmed = String.trim goal_id in
    if String.equal trimmed ""
    then Gco_rejected "goal_id is required"
    else (
      let backend_check =
        match Goal_verification.check_authority_backend config with
        | Ok () -> Ok ()
        | Error unavailable ->
          (match Goal_store.transact_goal config ~goal_id:trimmed (fun g -> Ok (g, ())) with
           | Ok _ -> Error (Gco_proof_backend_unavailable unavailable)
           | Error err -> Error (confirmation_outcome_of_write_error err))
      in
      match backend_check with
      | Error outcome -> outcome
      | Ok () ->
        (match
           Goal_store.transact_goal config ~goal_id:trimmed (fun goal ->
             Goal_verification.get_record_authoritative config ~goal_id:trimmed
             |> Result.map (fun record_opt -> goal, (goal, record_opt)))
         with
         | Error err -> confirmation_outcome_of_write_error err
         | Ok (_, (goal, record_opt)) ->
           let c_verification =
             Option.map (fun cv_record -> { cv_goal = goal; cv_record }) record_opt
           in
           Gco_ready
             { c_inspection_operator_id = operator_id
             ; c_runtime_instance_id = Build_identity.runtime_instance_id
             ; c_goal = goal
             ; c_verification
             }))
;;

let decode_task_history_event (raw : Yojson.Safe.t) : task_history_event_view =
  match raw with
  | `Assoc fields ->
    let the_source =
      match List.assoc_opt "source" fields with
      (* History_page uses the dated store path as the wire source. *)
      | Some (`String name) when String.equal name (Dated_jsonl.Store.Root.relative_path Events) ->
        Task.History_page.Audit
      | Some _ | None -> Task.History_page.Activity
    in
    let the_file =
      match List.assoc_opt "file" fields with
      | Some (`String f) -> f
      | Some _ | None -> ""
    in
    let the_offset =
      match List.assoc_opt "offset" fields with
      | Some (`Int o) -> o
      | Some _ | None -> 0
    in
    let the_event_json =
      match List.assoc_opt "event" fields with
      | Some ev -> Yojson.Safe.to_string ev
      | None -> Yojson.Safe.to_string raw
    in
    { the_source; the_file; the_offset; the_event_json }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    { the_source = Task.History_page.Activity
    ; the_file = ""
    ; the_offset = 0
    ; the_event_json = Yojson.Safe.to_string raw
    }
;;

let read_task_history_page ~(config : Workspace.config) ~task_id ~limit ~cursor =
  let module History = Task.History_page in
  let open Result.Syntax in
  let* task_id =
    if (not (String.equal task_id "")) && String.equal task_id (String.trim task_id)
    then Ok task_id
    else Error History.Invalid_request
  in
  let* max_events = if limit > 0 then Ok limit else Error History.Invalid_request in
  let* cursor =
    match cursor with
    | None -> Ok None
    | Some text -> Result.map Option.some (History.cursor_of_string text)
  in
  History.read ~config ~task_id ~max_events ?cursor ()
;;

type task_inspection_outcome =
  | Tio_backlog of task_inspection_found_view
  | Tio_archive of task_inspection_found_view
  | Tio_deletion_recorded of task_inspection_deletion_view
  | Tio_not_observed of string
  | Tio_invalid_request of string
  | Tio_unavailable of string

let read_task_inspection ~(config : Workspace.config) ~task_id =
  let trimmed = String.trim task_id in
  if String.equal trimmed ""
  then Tio_invalid_request "task_id is required"
  else (
    match Workspace_query.read_task_inspection_r config ~task_id:trimmed with
    | Error _ -> Tio_unavailable "task detail unavailable"
    | Ok Workspace_query.Task_unobserved -> Tio_not_observed trimmed
    | Ok (Workspace_query.Task_deletion_recorded receipt) ->
      let tid_cleanup =
        match receipt.Masc_domain.phase with
        | Masc_domain.Cleanup_required _ -> Tdcs_required
        | Masc_domain.Cleanup_verified -> Tdcs_verified
      in
      Tio_deletion_recorded
        { tid_task_id = trimmed
        ; tid_deletion_id = receipt.deletion_id
        ; tid_requested_at = receipt.requested_at
        ; tid_cleanup
        }
    | Ok (Workspace_query.Inspected_task { task; location }) ->
      (match Workspace_goal_index.read_goal_task_links_authoritative_r config with
       | Error _ -> Tio_unavailable "task detail unavailable"
       | Ok _ ->
         let found = { tif_task_id = trimmed; tif_task = task } in
         (match location with
          | Workspace_query.Task_backlog -> Tio_backlog found
          | Workspace_query.Task_archive -> Tio_archive found))
    | exception (Sys_error _ | Unix.Unix_error _ | Workspace_backlog.Backlog_read_failed _) ->
      Tio_unavailable "task detail unavailable")
;;

(* ------------------------------------------------------------------------- *)
(* GraphQL schema definitions (polymorphic in 'ctx)                          *)
(* ------------------------------------------------------------------------- *)

let make_fields (type ctx)
    ~(authorize :
        ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result)
    ~(goal_typ : (ctx, Goal_store.goal option) Schema.typ)
    ~(task_typ : (ctx, Masc_domain.task option) Schema.typ)
    ~(goal_store_unavailable_typ : (ctx, Goal_store.unavailable option) Schema.typ) :
    (ctx, unit) Schema.field list =
  (* ---- 1. Query.memoryDiff types ---- *)
  let memory_diff_scope_arg_typ =
    Arg.enum "MemoryDiffScope"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (memory_diff_scope_arg_name v) ~value:v)
           all_of_memory_diff_scope_arg)
  in
  let memory_diff_window_values =
    List.map
      (fun v -> Schema.enum_value (memory_diff_window_name v) ~value:v)
      all_memory_diff_windows
  in
  let memory_diff_window_arg_typ =
    Arg.enum "MemoryDiffWindow" ~values:memory_diff_window_values
  in
  let memory_diff_window_typ =
    Schema.enum "MemoryDiffWindow" ~values:memory_diff_window_values
  in
  let memory_retrieval_heat_tier_typ =
    Schema.enum "MemoryRetrievalHeatTier"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (retrieval_heat_tier_name v) ~value:v)
           all_retrieval_heat_tiers)
  in
  let world_memory_diff_op_typ =
    Schema.enum "WorldMemoryDiffOp"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (world_diff_op_name v) ~value:v)
           all_world_diff_ops)
  in
  let keeper_coverage_status_typ =
    Schema.enum "KeeperMemoryDiffCoverageStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (coverage_status_name v) ~value:v)
           all_coverage_statuses)
  in
  let keeper_limit_cause_typ =
    Schema.enum "KeeperMemoryDiffLimitCause"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (limit_cause_name v) ~value:v)
           all_limit_causes)
  in
  let keeper_diff_relation_typ =
    Schema.enum "KeeperMemoryDiffRelation"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (diff_relation_name v) ~value:v)
           all_diff_relations)
  in
  let keeper_diff_body_source_typ =
    Schema.enum "KeeperMemoryDiffBodySource"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (diff_body_source_name v) ~value:v)
           all_diff_body_sources)
  in
  let keeper_writer_act_typ =
    Schema.enum "KeeperMemoryWriterAct"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (writer_act_name v) ~value:v)
           all_writer_acts)
  in
  let keeper_writer_state_typ =
    Schema.enum "KeeperMemoryWriterState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (writer_state_name v) ~value:v)
           all_of_writer_state_enum)
  in
  let keeper_snapshot_kind_typ =
    Schema.enum "KeeperMemorySnapshotKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (snapshot_kind_name v) ~value:v)
           all_of_snapshot_kind_enum)
  in
  let memory_diff_range_typ =
    Schema.obj "MemoryDiffRange"
      ~fields:
        [ Schema.field "window" ~typ:memory_diff_window_typ ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.diff_range_view) -> r.window)
        ; Schema.field "endTotal" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.diff_range_view) -> r.end_total)
        ; Schema.field "fromRev" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.diff_range_view) -> r.from_rev)
        ; Schema.field "toRev" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.diff_range_view) -> r.to_rev)
        ; Schema.field "fromUnix" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.diff_range_view) -> r.from_unix)
        ; Schema.field "toUnix" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.diff_range_view) -> r.to_unix)
        ]
  in
  let heat_complete_typ =
    Schema.obj "MemoryRetrievalHeatComplete"
      ~fields:
        [ Schema.field "hot" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_complete_view) -> h.hc_hot)
        ; Schema.field "warm" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_complete_view) -> h.hc_warm)
        ; Schema.field "cold" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_complete_view) -> h.hc_cold)
        ; Schema.field "neverRetrieved" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_complete_view) -> h.hc_never_retrieved)
        ; Schema.field "totalEvents" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_complete_view) -> h.hc_total_events)
        ; Schema.field "unreadableEventLines" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_complete_view) -> h.hc_unreadable_event_lines)
        ]
  in
  let heat_incomplete_typ =
    Schema.obj "MemoryRetrievalHeatIncomplete"
      ~fields:
        [ Schema.field "inventoryUnavailable" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_incomplete_view) -> h.hi_inventory_unavailable)
        ; Schema.field "failedEventSources" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_incomplete_view) -> h.hi_failed_event_sources)
        ; Schema.field "failedSnapshots" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_incomplete_view) -> h.hi_failed_snapshots)
        ; Schema.field "unreadableEventLines" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : heat_incomplete_view) -> h.hi_unreadable_event_lines)
        ]
  in
  let memory_retrieval_heat_typ = Schema.union "MemoryRetrievalHeat" in
  let heat_as_complete = Schema.add_type memory_retrieval_heat_typ heat_complete_typ in
  let heat_as_incomplete = Schema.add_type memory_retrieval_heat_typ heat_incomplete_typ in
  let wrap_retrieval_heat = function
    | Mdp.Heat_complete
        { hot; warm; cold; never_retrieved; total_events; unreadable_event_lines } ->
      heat_as_complete
        { hc_hot = hot
        ; hc_warm = warm
        ; hc_cold = cold
        ; hc_never_retrieved = never_retrieved
        ; hc_total_events = total_events
        ; hc_unreadable_event_lines = unreadable_event_lines
        }
    | Mdp.Heat_incomplete
        { inventory_unavailable
        ; failed_event_sources
        ; failed_snapshots
        ; unreadable_event_lines
        } ->
      heat_as_incomplete
        { hi_inventory_unavailable = inventory_unavailable
        ; hi_failed_event_sources = failed_event_sources
        ; hi_failed_snapshots = failed_snapshots
        ; hi_unreadable_event_lines = unreadable_event_lines
        }
  in
  let world_counts_typ =
    Schema.obj "WorldMemoryDiffCounts"
      ~fields:
        [ Schema.field "totalClaimsNow" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.world_diff_counts) -> c.total_claims_now)
        ; Schema.field "added" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.world_diff_counts) -> c.added)
        ; Schema.field "updated" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.world_diff_counts) -> c.updated)
        ; Schema.field "retracted" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.world_diff_counts) -> c.retracted)
        ; Schema.field "incompleteBatches" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.world_diff_counts) -> c.incomplete_batches)
        ; Schema.field "abortedBatches" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.world_diff_counts) -> c.aborted_batches)
        ]
  in
  let world_history_typ =
    Schema.obj "WorldMemoryDiffHistory"
      ~fields:
        [ Schema.field "edgeChanges" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : Mdp.world_diff_history) -> h.edge_changes)
        ; Schema.field "indexUpdates" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : Mdp.world_diff_history) -> h.index_updates)
        ; Schema.field "digestCommits" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : Mdp.world_diff_history) -> h.digest_commits)
        ; Schema.field "missingEvidence" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (h : Mdp.world_diff_history) -> h.missing_evidence)
        ; Schema.field "retainedFromSeq" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (h : Mdp.world_diff_history) -> h.retained_from_seq)
        ]
  in
  let world_replacement_endpoint_typ =
    Schema.obj "WorldMemoryDiffReplacementEndpoint"
      ~fields:
        [ Schema.field "factId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_replacement_endpoint) -> e.fact_id)
        ; Schema.field "claim" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_replacement_endpoint) -> e.claim)
        ]
  in
  let world_replacement_typ =
    Schema.obj "WorldMemoryDiffReplacement"
      ~fields:
        [ Schema.field "predecessor"
            ~typ:(Schema.non_null world_replacement_endpoint_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.world_replacement) -> r.predecessor)
        ; Schema.field "successor"
            ~typ:(Schema.non_null world_replacement_endpoint_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.world_replacement) -> r.successor)
        ]
  in
  let world_revision_typ =
    Schema.obj "WorldMemoryDiffRevision"
      ~fields:
        [ Schema.field "rev" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.world_revision) -> r.rev)
        ; Schema.field "batchId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.world_revision) -> r.batch_id)
        ; Schema.field "factId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.world_revision) -> r.fact_id)
        ; Schema.field "recordedAt" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.world_revision) -> r.recorded_at)
        ; Schema.field "op" ~typ:(Schema.non_null world_memory_diff_op_typ) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.world_revision) -> r.op)
        ; Schema.field "replacement" ~typ:world_replacement_typ ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.world_revision) -> r.replacement)
        ]
  in
  let world_change_entry_typ =
    Schema.obj "WorldMemoryDiffChangeEntry"
      ~fields:
        [ Schema.field "seq" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.seq)
        ; Schema.field "factId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.fact_id)
        ; Schema.field "claimId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.claim_id)
        ; Schema.field "summary" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.summary)
        ; Schema.field "recordedAt" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.recorded_at)
        ; Schema.field "claimText" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.claim_text)
        ; Schema.field "beforeText" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.before_text)
        ; Schema.field "authorKeeper" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.author_keeper)
        ; Schema.field "ts" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.ts)
        ; Schema.field "batchId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.batch_id)
        ; Schema.field "payloadJson" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.payload_json)
        ; Schema.field "currentRevision" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.current_revision)
        ; Schema.field "currentLifecycle" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_change_entry) -> e.current_lifecycle)
        ]
  in
  let world_updated_entry_typ =
    Schema.obj "WorldMemoryDiffUpdatedEntry"
      ~fields:
        [ Schema.field "seq" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.seq)
        ; Schema.field "factId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.fact_id)
        ; Schema.field "claimId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.claim_id)
        ; Schema.field "summary" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.summary)
        ; Schema.field "recordedAt" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.recorded_at)
        ; Schema.field "claimText" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.claim_text)
        ; Schema.field "beforeText" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.before_text)
        ; Schema.field "authorKeeper" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.author_keeper)
        ; Schema.field "ts" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.ts)
        ; Schema.field "afterJson" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.after_json)
        ; Schema.field "currentRevision" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.current_revision)
        ; Schema.field "currentLifecycle" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.world_updated_entry) -> e.current_lifecycle)
        ]
  in
  let world_memory_diff_typ =
    Schema.obj "WorldMemoryDiff"
      ~fields:
        [ Schema.field "source" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.source)
        ; Schema.field "observedRev" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.observed_rev)
        ; Schema.field "range" ~typ:(Schema.non_null memory_diff_range_typ) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.range)
        ; Schema.field "counts" ~typ:(Schema.non_null world_counts_typ) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.counts)
        ; Schema.field "history" ~typ:(Schema.non_null world_history_typ) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.history)
        ; Schema.field "retrievalHeat"
            ~typ:(Schema.non_null memory_retrieval_heat_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> wrap_retrieval_heat d.retrieval_heat)
        ; Schema.field "revisions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null world_revision_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.revisions)
        ; Schema.field "added"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null world_change_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.added)
        ; Schema.field "updated"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null world_updated_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.updated)
        ; Schema.field "retracted"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null world_change_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.retracted)
        ; Schema.field "unparseableTimestamps" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.world_diff) -> d.unparseable_timestamps)
        ]
  in
  let keeper_folded_history_typ =
    Schema.obj "KeeperMemoryFoldedHistory"
      ~fields:
        [ Schema.field "throughSeq" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_folded_history) -> f.through_seq)
        ; Schema.field "minRevision" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_folded_history) -> f.min_revision)
        ; Schema.field "maxRevision" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_folded_history) -> f.max_revision)
        ; Schema.field "minAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_folded_history) -> f.min_at)
        ; Schema.field "maxAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_folded_history) -> f.max_at)
        ]
  in
  let keeper_sequence_gap_typ =
    Schema.obj "KeeperMemorySequenceGap"
      ~fields:
        [ Schema.field "first" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (g : Mdp.keeper_sequence_gap) -> g.first)
        ; Schema.field "last" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (g : Mdp.keeper_sequence_gap) -> g.last)
        ]
  in
  let keeper_coverage_typ =
    Schema.obj "KeeperMemoryDiffCoverage"
      ~fields:
        [ Schema.field "status" ~typ:(Schema.non_null keeper_coverage_status_typ) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.status)
        ; Schema.field "foldedDetail" ~typ:keeper_folded_history_typ ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.folded_detail)
        ; Schema.field "retentionApplies" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.retention_applies)
        ; Schema.field "inputLimited" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.input_limited)
        ; Schema.field "outputLimited" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.output_limited)
        ; Schema.field "limitCauses"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_limit_cause_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.limit_causes)
        ; Schema.field "rowLimit" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.row_limit)
        ; Schema.field "byteLimit" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.byte_limit)
        ; Schema.field "conflictingSequences" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.conflicting_sequences)
        ; Schema.field "unsequencedInWindow" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.unsequenced_in_window)
        ; Schema.field "unplacedInRevisionRange" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.unplaced_in_revision_range)
        ; Schema.field "missingSequences"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_sequence_gap_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.missing_sequences)
        ; Schema.field "snapshotAhead" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.snapshot_ahead)
        ; Schema.field "snapshotBehind" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.snapshot_behind)
        ; Schema.field "unreadableLines" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.unreadable_lines)
        ; Schema.field "unresolvedSuccessors" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_coverage) -> c.unresolved_successors)
        ]
  in
  let keeper_counts_typ =
    Schema.obj "KeeperMemoryDiffCounts"
      ~fields:
        [ Schema.field "totalFactsNow" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_counts) -> c.total_facts_now)
        ; Schema.field "added" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_counts) -> c.added)
        ; Schema.field "updated" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_counts) -> c.updated)
        ; Schema.field "retracted" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_counts) -> c.retracted)
        ; Schema.field "invalidated" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_counts) -> c.invalidated)
        ; Schema.field "journalFailuresInWindow" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_counts) -> c.journal_failures_in_window)
        ; Schema.field "journalQuarantinesInWindow" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_counts) -> c.journal_quarantines_in_window)
        ; Schema.field "undecodableJournalLines" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Mdp.keeper_diff_counts) -> c.undecodable_journal_lines)
        ]
  in
  let keeper_fact_typ =
    Schema.obj "KeeperMemoryDiffFact"
      ~fields:
        [ Schema.field "memoryId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_diff_fact) -> f.memory_id)
        ; Schema.field "category" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_diff_fact) -> f.category)
        ; Schema.field "origin" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_diff_fact) -> f.origin)
        ; Schema.field "text" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_diff_fact) -> f.text)
        ; Schema.field "firstSeenUnix" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_diff_fact) -> f.first_seen_unix)
        ; Schema.field "lastSeenUnix" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_diff_fact) -> f.last_seen_unix)
        ; Schema.field "retrievalCount" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_diff_fact) -> f.retrieval_count)
        ; Schema.field "lastRetrievedAtUnix" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_diff_fact) -> f.last_retrieved_at_unix)
        ; Schema.field "heat" ~typ:memory_retrieval_heat_tier_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Mdp.keeper_diff_fact) -> f.heat)
        ]
  in
  let keeper_revision_typ =
    Schema.obj "KeeperMemoryDiffRevision"
      ~fields:
        [ Schema.field "seq" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.keeper_diff_revision) -> r.seq)
        ; Schema.field "rev" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.keeper_diff_revision) -> r.rev)
        ; Schema.field "atUnix" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.keeper_diff_revision) -> r.at_unix)
        ; Schema.field "source" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.keeper_diff_revision) -> r.source)
        ; Schema.field "added" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.keeper_diff_revision) -> r.added)
        ; Schema.field "removed" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.keeper_diff_revision) -> r.removed)
        ; Schema.field "invalidated" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Mdp.keeper_diff_revision) -> r.invalidated)
        ]
  in
  let keeper_added_typ =
    Schema.obj "KeeperMemoryDiffAddedFact"
      ~fields:
        [ Schema.field "order" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_added) -> e.order)
        ; Schema.field "seq" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_added) -> e.seq)
        ; Schema.field "atUnix" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_added) -> e.at_unix)
        ; Schema.field "addedAtRev" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_added) -> e.added_at_rev)
        ; Schema.field "fact" ~typ:(Schema.non_null keeper_fact_typ) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_added) -> e.fact)
        ]
  in
  let keeper_updated_typ =
    Schema.obj "KeeperMemoryDiffUpdatedFact"
      ~fields:
        [ Schema.field "order" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_updated) -> e.order)
        ; Schema.field "seq" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_updated) -> e.seq)
        ; Schema.field "atUnix" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_updated) -> e.at_unix)
        ; Schema.field "relation" ~typ:(Schema.non_null keeper_diff_relation_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_updated) -> e.relation)
        ; Schema.field "atRev" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_updated) -> e.at_rev)
        ; Schema.field "before" ~typ:(Schema.non_null keeper_fact_typ) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_updated) -> e.before)
        ; Schema.field "after" ~typ:(Schema.non_null keeper_fact_typ) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_updated) -> e.after)
        ; Schema.field "afterSource"
            ~typ:(Schema.non_null keeper_diff_body_source_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_updated) -> e.after_source)
        ]
  in
  let keeper_retracted_typ =
    Schema.obj "KeeperMemoryDiffRetractedFact"
      ~fields:
        [ Schema.field "order" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_retracted) -> e.order)
        ; Schema.field "seq" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_retracted) -> e.seq)
        ; Schema.field "atUnix" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_retracted) -> e.at_unix)
        ; Schema.field "memoryId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_retracted) -> e.memory_id)
        ; Schema.field "category" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_retracted) -> e.category)
        ; Schema.field "text" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_retracted) -> e.text)
        ; Schema.field "removedAtRev" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_retracted) -> e.removed_at_rev)
        ; Schema.field "removedBy" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_retracted) -> e.removed_by)
        ; Schema.field "dropReason" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_retracted) -> e.drop_reason)
        ]
  in
  let keeper_invalidated_typ =
    Schema.obj "KeeperMemoryDiffInvalidatedFact"
      ~fields:
        [ Schema.field "order" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_invalidated) -> e.order)
        ; Schema.field "seq" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_invalidated) -> e.seq)
        ; Schema.field "atUnix" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_invalidated) -> e.at_unix)
        ; Schema.field "memoryId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_invalidated) -> e.memory_id)
        ; Schema.field "text" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_invalidated) -> e.text)
        ; Schema.field "atRev" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_invalidated) -> e.at_rev)
        ; Schema.field "missingPremiseIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_invalidated) -> e.missing_premise_ids)
        ]
  in
  let keeper_unresolved_typ =
    Schema.obj "KeeperMemoryDiffUnresolvedLink"
      ~fields:
        [ Schema.field "order" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_unresolved) -> e.order)
        ; Schema.field "seq" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_unresolved) -> e.seq)
        ; Schema.field "atUnix" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_unresolved) -> e.at_unix)
        ; Schema.field "beforeId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_unresolved) -> e.before_id)
        ; Schema.field "afterId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_unresolved) -> e.after_id)
        ; Schema.field "relation" ~typ:(Schema.non_null keeper_diff_relation_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_unresolved) -> e.relation)
        ; Schema.field "atRev" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (e : Mdp.keeper_diff_unresolved) -> e.at_rev)
        ]
  in
  let keeper_snapshot_file_typ =
    Schema.obj "KeeperMemorySnapshotFile"
      ~fields:
        [ Schema.field "kind" ~typ:(Schema.non_null keeper_snapshot_kind_typ) ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_writer_health.snapshot_file) ->
              classify_snapshot_file f)
        ; Schema.field "sha" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_writer_health.snapshot_file) ->
              match f with
              | Keeper_memory_writer_health.Snapshot_present { sha; bytes = _ } -> Some sha
              | Keeper_memory_writer_health.Snapshot_fault _ -> None)
        ; Schema.field "bytes" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_writer_health.snapshot_file) ->
              match f with
              | Keeper_memory_writer_health.Snapshot_present { sha = _; bytes } -> Some bytes
              | Keeper_memory_writer_health.Snapshot_fault _ -> None)
        ]
  in
  let keeper_writer_none_in_process_typ =
    Schema.obj "KeeperMemoryWriterNoneInProcess"
      ~fields:
        [ Schema.field "available" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ () -> false)
        ]
  in
  let keeper_writer_none_typ =
    Schema.obj "KeeperMemoryWriterNone"
      ~fields:
        [ Schema.field "keeper" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (keeper : string) -> keeper)
        ]
  in
  let keeper_writer_active_typ =
    Schema.obj "KeeperMemoryWriterActive"
      ~fields:
        [ Schema.field "state" ~typ:(Schema.non_null keeper_writer_state_typ) ~args:Arg.[]
            ~resolve:(fun _ (row : Keeper_memory_writer_health.row) ->
              fst (classify_writer_state row.state))
        ; Schema.field "stopReason" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (row : Keeper_memory_writer_health.row) ->
              snd (classify_writer_state row.state))
        ; Schema.field "availableActs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_writer_act_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (row : Keeper_memory_writer_health.row) -> row.available_acts)
        ; Schema.field "snapshotFile" ~typ:keeper_snapshot_file_typ ~args:Arg.[]
            ~resolve:(fun _ (row : Keeper_memory_writer_health.row) -> row.snapshot_file)
        ]
  in
  let keeper_writer_status_typ = Schema.union "KeeperMemoryWriterStatus" in
  let writer_as_none_in_process =
    Schema.add_type keeper_writer_status_typ keeper_writer_none_in_process_typ
  in
  let writer_as_none = Schema.add_type keeper_writer_status_typ keeper_writer_none_typ in
  let writer_as_active = Schema.add_type keeper_writer_status_typ keeper_writer_active_typ in
  let keeper_memory_diff_typ =
    Schema.obj "KeeperMemoryDiff"
      ~fields:
        [ Schema.field "keeper" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.keeper)
        ; Schema.field "range" ~typ:(Schema.non_null memory_diff_range_typ) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.range)
        ; Schema.field "coverage" ~typ:(Schema.non_null keeper_coverage_typ) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.coverage)
        ; Schema.field "counts" ~typ:(Schema.non_null keeper_counts_typ) ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.counts)
        ; Schema.field "retrievalHeat"
            ~typ:(Schema.non_null memory_retrieval_heat_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> wrap_retrieval_heat d.retrieval_heat)
        ; Schema.field "revisions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_revision_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.revisions)
        ; Schema.field "added"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_added_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.added)
        ; Schema.field "updated"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_updated_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.updated)
        ; Schema.field "retracted"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_retracted_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.retracted)
        ; Schema.field "invalidated"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_invalidated_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.invalidated)
        ; Schema.field "unresolvedLinks"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_unresolved_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) -> d.unresolved_links)
        ; Schema.field "writerStatus"
            ~typ:(Schema.non_null keeper_writer_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Mdp.keeper_diff) ->
              match d.writer_status with
              | Keeper_memory_writer_health.Keeper_writer_none_in_process ->
                writer_as_none_in_process ()
              | Keeper_memory_writer_health.Keeper_writer_none ->
                writer_as_none d.keeper
              | Keeper_memory_writer_health.Keeper_writer_active row ->
                writer_as_active row)
        ]
  in
  let memory_diff_unavailable_typ =
    Schema.obj "MemoryDiffUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let memory_diff_result_typ = Schema.union "MemoryDiffResult" in
  let diff_as_world = Schema.add_type memory_diff_result_typ world_memory_diff_typ in
  let diff_as_keeper = Schema.add_type memory_diff_result_typ keeper_memory_diff_typ in
  let diff_as_unavailable =
    Schema.add_type memory_diff_result_typ memory_diff_unavailable_typ
  in

  (* ---- 2. Query.goalConfirmation types ---- *)
  let confirmation_authority_kind_typ =
    Schema.enum "GoalConfirmationAuthorityKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (confirmation_authority_kind_name v) ~value:v)
           all_of_confirmation_authority_kind_enum)
  in
  let confirmation_verdict_outcome_typ =
    Schema.enum "GoalConfirmationVerdictOutcome"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (confirmation_verdict_outcome_name v) ~value:v)
           all_of_confirmation_verdict_outcome_enum)
  in
  let confirmation_verdict_typ =
    Schema.obj "GoalConfirmationVerdict"
      ~fields:
        [ Schema.field "outcome"
            ~typ:(Schema.non_null confirmation_verdict_outcome_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) ->
              match v.outcome with
              | Goal_verification.Proven -> Cvo_proven
              | Goal_verification.Refuted _ -> Cvo_refuted)
        ; Schema.field "reason" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) ->
              match v.outcome with
              | Goal_verification.Proven -> None
              | Goal_verification.Refuted { reason } -> Some reason)
        ; Schema.field "requestId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) -> v.request_id)
        ; Schema.field "criterionRevision" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) ->
              let (Goal_store.Criterion { revision; _ }) = v.criterion in
              revision)
        ; Schema.field "verificationRunId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) -> v.verification_run_id)
        ; Schema.field "authorityKind"
            ~typ:(Schema.non_null confirmation_authority_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) ->
              match v.authority with
              | Masc_domain.System_llm_agent _ -> Cak_system_llm_agent
              | Masc_domain.Human_operator _ -> Cak_human_operator)
        ; Schema.field "actor" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) ->
              match v.authority with
              | Masc_domain.System_llm_agent { agent_run_id } -> agent_run_id
              | Masc_domain.Human_operator { operator_id } -> operator_id)
        ; Schema.field "evidence" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) -> v.evidence)
        ; Schema.field "recordedAt" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) -> v.recorded_at)
        ]
  in
  let confirmation_idle_typ =
    Schema.obj "GoalConfirmationIdle"
      ~fields:
        [ Schema.field "state" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ () -> "idle")
        ]
  in
  let confirmation_pending_typ =
    Schema.obj "GoalConfirmationProofPending"
      ~fields:
        [ Schema.field "requestId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (p : confirmation_pending_view) -> p.cp_request_id)
        ; Schema.field "requestedAt" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (p : confirmation_pending_view) -> p.cp_requested_at)
        ; Schema.field "criterionRevision" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (p : confirmation_pending_view) -> p.cp_criterion_revision)
        ]
  in
  let confirmation_proven_typ =
    Schema.obj "GoalConfirmationProofProven"
      ~fields:
        [ Schema.field "verdict" ~typ:(Schema.non_null confirmation_verdict_typ) ~args:Arg.[]
            ~resolve:(fun _ (v : Goal_verification.verdict) -> v)
        ]
  in
  let confirmation_refuted_typ =
    Schema.obj "GoalConfirmationProofRefuted"
      ~fields:
        [ Schema.field "verdict" ~typ:(Schema.non_null confirmation_verdict_typ) ~args:Arg.[]
            ~resolve:(fun _ (r : confirmation_refuted_view) -> r.cr_verdict)
        ; Schema.field "reason" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (r : confirmation_refuted_view) -> r.cr_reason)
        ]
  in
  let confirmation_human_confirmed_typ =
    Schema.obj "GoalConfirmationHumanConfirmed"
      ~fields:
        [ Schema.field "verdict" ~typ:(Schema.non_null confirmation_verdict_typ) ~args:Arg.[]
            ~resolve:(fun _ (h : confirmation_human_confirmed_view) -> h.chc_verdict)
        ; Schema.field "operatorId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (h : confirmation_human_confirmed_view) -> h.chc_operator_id)
        ; Schema.field "confirmedAt" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (h : confirmation_human_confirmed_view) -> h.chc_confirmed_at)
        ]
  in
  let confirmation_stale_typ =
    Schema.obj "GoalConfirmationStaleCriterion"
      ~fields:
        [ Schema.field "historicalState" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (s : confirmation_stale_view) -> s.cs_historical_state)
        ; Schema.field "historicalVerdict" ~typ:confirmation_verdict_typ ~args:Arg.[]
            ~resolve:(fun _ (s : confirmation_stale_view) -> s.cs_historical_verdict)
        ; Schema.field "historicalRequestId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (s : confirmation_stale_view) -> s.cs_historical_request_id)
        ; Schema.field "historicalRequestedAt" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (s : confirmation_stale_view) -> s.cs_historical_requested_at)
        ; Schema.field "historicalOperatorId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (s : confirmation_stale_view) -> s.cs_historical_operator_id)
        ; Schema.field "historicalConfirmedAt" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (s : confirmation_stale_view) -> s.cs_historical_confirmed_at)
        ]
  in
  let confirmation_completion_typ = Schema.union "GoalConfirmationCompletion" in
  let comp_as_idle = Schema.add_type confirmation_completion_typ confirmation_idle_typ in
  let comp_as_pending = Schema.add_type confirmation_completion_typ confirmation_pending_typ in
  let comp_as_proven = Schema.add_type confirmation_completion_typ confirmation_proven_typ in
  let comp_as_refuted = Schema.add_type confirmation_completion_typ confirmation_refuted_typ in
  let comp_as_confirmed =
    Schema.add_type confirmation_completion_typ confirmation_human_confirmed_typ
  in
  let comp_as_stale = Schema.add_type confirmation_completion_typ confirmation_stale_typ in
  let wrap_confirmation_completion (v : confirmation_verification_view) =
    match Goal_verification.relation_for_goal ~goal:v.cv_goal v.cv_record with
    | Goal_verification.Stale_criterion ->
      let stale =
        match v.cv_record.completion with
        | Goal_verification.Completion_idle ->
          { cs_historical_state = "idle"
          ; cs_historical_verdict = None
          ; cs_historical_request_id = None
          ; cs_historical_requested_at = None
          ; cs_historical_operator_id = None
          ; cs_historical_confirmed_at = None
          }
        | Goal_verification.Proof_pending { requested_at; request_id; criterion = _ } ->
          { cs_historical_state = "proof_pending"
          ; cs_historical_verdict = None
          ; cs_historical_request_id = Some request_id
          ; cs_historical_requested_at = Some requested_at
          ; cs_historical_operator_id = None
          ; cs_historical_confirmed_at = None
          }
        | Goal_verification.Proof_proven verdict ->
          { cs_historical_state = "proof_proven"
          ; cs_historical_verdict = Some verdict
          ; cs_historical_request_id = Some verdict.request_id
          ; cs_historical_requested_at = None
          ; cs_historical_operator_id = None
          ; cs_historical_confirmed_at = None
          }
        | Goal_verification.Proof_refuted verdict ->
          { cs_historical_state = "proof_refuted"
          ; cs_historical_verdict = Some verdict
          ; cs_historical_request_id = Some verdict.request_id
          ; cs_historical_requested_at = None
          ; cs_historical_operator_id = None
          ; cs_historical_confirmed_at = None
          }
        | Goal_verification.Human_confirmed (verdict, conf) ->
          { cs_historical_state = "human_confirmed"
          ; cs_historical_verdict = Some verdict
          ; cs_historical_request_id = Some verdict.request_id
          ; cs_historical_requested_at = None
          ; cs_historical_operator_id = Some conf.operator_id
          ; cs_historical_confirmed_at = Some conf.confirmed_at
          }
      in
      comp_as_stale stale
    | Goal_verification.Current ->
      (match v.cv_record.completion with
       | Goal_verification.Completion_idle -> comp_as_idle ()
       | Goal_verification.Proof_pending { requested_at; request_id; criterion } ->
         let (Goal_store.Criterion { revision; _ }) = criterion in
         comp_as_pending
           { cp_request_id = request_id
           ; cp_requested_at = requested_at
           ; cp_criterion_revision = revision
           }
       | Goal_verification.Proof_proven verdict -> comp_as_proven verdict
       | Goal_verification.Proof_refuted verdict ->
         let cr_reason =
           match verdict.outcome with
           | Goal_verification.Refuted { reason } -> reason
           | Goal_verification.Proven -> ""
         in
         comp_as_refuted { cr_verdict = verdict; cr_reason }
       | Goal_verification.Human_confirmed (verdict, conf) ->
         comp_as_confirmed
           { chc_verdict = verdict
           ; chc_operator_id = conf.operator_id
           ; chc_confirmed_at = conf.confirmed_at
           })
  in
  let confirmation_verification_typ =
    Schema.obj "GoalConfirmationVerification"
      ~fields:
        [ Schema.field "goalId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : confirmation_verification_view) -> v.cv_record.goal_id)
        ; Schema.field "updatedAt" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : confirmation_verification_view) -> v.cv_record.updated_at)
        ; Schema.field "submittedEvidenceCount" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (v : confirmation_verification_view) ->
              List.length v.cv_record.submitted_evidence)
        ; Schema.field "completion"
            ~typ:(Schema.non_null confirmation_completion_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : confirmation_verification_view) ->
              wrap_confirmation_completion v)
        ]
  in
  let confirmation_ready_typ =
    Schema.obj "GoalConfirmationReady"
      ~fields:
        [ Schema.field "inspectionOperatorId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : confirmation_ready_view) -> r.c_inspection_operator_id)
        ; Schema.field "runtimeInstanceId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (r : confirmation_ready_view) -> r.c_runtime_instance_id)
        ; Schema.field "goal" ~typ:(Schema.non_null goal_typ) ~args:Arg.[]
            ~resolve:(fun _ (r : confirmation_ready_view) -> r.c_goal)
        ; Schema.field "verification" ~typ:confirmation_verification_typ ~args:Arg.[]
            ~resolve:(fun _ (r : confirmation_ready_view) -> r.c_verification)
        ]
  in
  let confirmation_rejected_typ =
    Schema.obj "GoalConfirmationRejected"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let confirmation_invalid_workspace_typ =
    Schema.obj "GoalConfirmationInvalidWorkspace"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let confirmation_workspace_mismatch_typ =
    Schema.obj "GoalConfirmationWorkspaceMismatch"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let confirmation_proof_backend_unavailable_typ =
    Schema.obj "GoalConfirmationProofBackendUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let goal_confirmation_result_typ = Schema.union "GoalConfirmationResult" in
  let gcr_as_ready = Schema.add_type goal_confirmation_result_typ confirmation_ready_typ in
  let gcr_as_rejected =
    Schema.add_type goal_confirmation_result_typ confirmation_rejected_typ
  in
  let gcr_as_invalid_ws =
    Schema.add_type goal_confirmation_result_typ confirmation_invalid_workspace_typ
  in
  let gcr_as_mismatch_ws =
    Schema.add_type goal_confirmation_result_typ confirmation_workspace_mismatch_typ
  in
  let gcr_as_store_unavailable =
    Schema.add_type goal_confirmation_result_typ goal_store_unavailable_typ
  in
  let gcr_as_proof_backend =
    Schema.add_type goal_confirmation_result_typ confirmation_proof_backend_unavailable_typ
  in

  (* ---- 3. Query.configSchema types ---- *)
  let config_category_kind_typ =
    Schema.enum "ConfigSchemaCategoryKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_category_kind_name v) ~value:v)
           Csp.all_config_categories)
  in
  let config_field_type_typ =
    Schema.enum "ConfigFieldType"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_field_type_name v) ~value:v)
           all_of_config_field_type_enum)
  in
  let config_provenance_typ =
    Schema.enum "ConfigProvenance"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_provenance_name v) ~value:v)
           all_config_provenances)
  in
  let config_reload_scope_typ =
    Schema.enum "ConfigReloadScope"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_reload_scope_name v) ~value:v)
           all_config_reload_scopes)
  in
  let config_int_range_typ =
    Schema.obj "ConfigIntRange"
      ~fields:
        [ Schema.field "minInclusive" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (r : config_int_range_view) -> r.cir_min_inclusive)
        ; Schema.field "maxInclusive" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (r : config_int_range_view) -> r.cir_max_inclusive)
        ]
  in
  let config_float_range_typ =
    Schema.obj "ConfigFloatRange"
      ~fields:
        [ Schema.field "minInclusive" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : config_float_range_view) -> r.cfr_min_inclusive)
        ; Schema.field "minExclusive" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : config_float_range_view) -> r.cfr_min_exclusive)
        ; Schema.field "maxInclusive" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : config_float_range_view) -> r.cfr_max_inclusive)
        ]
  in
  let config_bool_value_typ =
    Schema.obj "ConfigBoolValue"
      ~fields:
        [ Schema.field "value" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (v : bool) -> v)
        ]
  in
  let config_int_value_typ =
    Schema.obj "ConfigIntValue"
      ~fields:
        [ Schema.field "value" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (v : int) -> v)
        ]
  in
  let config_float_value_typ =
    Schema.obj "ConfigFloatValue"
      ~fields:
        [ Schema.field "value" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (v : float) -> v)
        ]
  in
  let config_string_value_typ =
    Schema.obj "ConfigStringValue"
      ~fields:
        [ Schema.field "value" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : string) -> v)
        ]
  in
  let config_string_list_value_typ =
    Schema.obj "ConfigStringListValue"
      ~fields:
        [ Schema.field "values"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (vs : string list) -> vs)
        ]
  in
  let config_structured_value_typ =
    Schema.obj "ConfigStructuredValue"
      ~fields:
        [ Schema.field "json" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (j : string) -> j)
        ]
  in
  let config_secret_value_typ =
    Schema.obj "ConfigSecretValue"
      ~fields:
        [ Schema.field "configured" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (s : config_secret_value_view) -> s.csv_configured)
        ; Schema.field "masked" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (s : config_secret_value_view) -> s.csv_masked)
        ; Schema.field "source" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (s : config_secret_value_view) -> s.csv_source)
        ]
  in
  let config_field_value_typ = Schema.union "ConfigFieldValue" in
  let cfv_as_bool = Schema.add_type config_field_value_typ config_bool_value_typ in
  let cfv_as_int = Schema.add_type config_field_value_typ config_int_value_typ in
  let cfv_as_float = Schema.add_type config_field_value_typ config_float_value_typ in
  let cfv_as_string = Schema.add_type config_field_value_typ config_string_value_typ in
  let cfv_as_string_list =
    Schema.add_type config_field_value_typ config_string_list_value_typ
  in
  let cfv_as_structured =
    Schema.add_type config_field_value_typ config_structured_value_typ
  in
  let cfv_as_secret = Schema.add_type config_field_value_typ config_secret_value_typ in
  let wrap_config_value = function
    | Csp.Val_null -> None
    | Csp.Val_bool b -> Some (cfv_as_bool b)
    | Csp.Val_int i -> Some (cfv_as_int i)
    | Csp.Val_float f -> Some (cfv_as_float f)
    | Csp.Val_string s -> Some (cfv_as_string s)
    | Csp.Val_string_list xs -> Some (cfv_as_string_list xs)
    | Csp.Val_structured j -> Some (cfv_as_structured (Yojson.Safe.to_string j))
    | Csp.Val_secret { configured; masked; source } ->
      Some (cfv_as_secret { csv_configured = configured; csv_masked = masked; csv_source = source })
  in
  let config_schema_field_typ =
    Schema.obj "ConfigSchemaField"
      ~fields:
        [ Schema.field "table" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.table)
        ; Schema.field "key" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.key)
        ; Schema.field "fullKey" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.full_key)
        ; Schema.field "env" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.env)
        ; Schema.field "fieldType" ~typ:(Schema.non_null config_field_type_typ) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> config_field_type_of_kind f.kind)
        ; Schema.field "enumValues" ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              match f.kind with
              | Cfk.Enum { first; rest } | Cfk.Runtime_target { first; rest } ->
                Some (first :: rest)
              | Cfk.Boolean | Cfk.Integer _ | Cfk.Float _ | Cfk.Line | Cfk.Text
              | Cfk.String_list | Cfk.Structured | Cfk.Secret -> None)
        ; Schema.field "intRange" ~typ:config_int_range_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              match f.kind with
              | Cfk.Integer { min_inclusive = None; max_inclusive = None } -> None
              | Cfk.Integer { min_inclusive; max_inclusive } ->
                Some { cir_min_inclusive = min_inclusive; cir_max_inclusive = max_inclusive }
              | Cfk.Boolean | Cfk.Float _ | Cfk.Line | Cfk.Text | Cfk.Enum _
              | Cfk.Runtime_target _ | Cfk.String_list | Cfk.Structured | Cfk.Secret -> None)
        ; Schema.field "floatRange" ~typ:config_float_range_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              match f.kind with
              | Cfk.Float { min_inclusive = None; min_exclusive = None; max_inclusive = None }
                -> None
              | Cfk.Float { min_inclusive; min_exclusive; max_inclusive } ->
                Some
                  { cfr_min_inclusive = min_inclusive
                  ; cfr_min_exclusive = min_exclusive
                  ; cfr_max_inclusive = max_inclusive
                  }
              | Cfk.Boolean | Cfk.Integer _ | Cfk.Line | Cfk.Text | Cfk.Enum _
              | Cfk.Runtime_target _ | Cfk.String_list | Cfk.Structured | Cfk.Secret -> None)
        ; Schema.field "currentValue" ~typ:config_field_value_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> wrap_config_value f.current_value)
        ; Schema.field "defaultValue" ~typ:config_field_value_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> wrap_config_value f.default_value)
        ; Schema.field "provenance" ~typ:(Schema.non_null config_provenance_typ) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.provenance)
        ; Schema.field "reloadScope" ~typ:(Schema.non_null config_reload_scope_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.reload_scope)
        ; Schema.field "secret" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.secret)
        ; Schema.field "writable" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.writable)
        ; Schema.field "description" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.description)
        ; Schema.field "label" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.label)
        ; Schema.field "entityGroup" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.entity_group)
        ; Schema.field "entityTitle" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.entity_title)
        ; Schema.field "subGroup" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.sub_group)
        ]
  in
  let config_schema_category_typ =
    Schema.obj "ConfigSchemaCategory"
      ~fields:
        [ Schema.field "categoryId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> c.id)
        ; Schema.field "category" ~typ:(Schema.non_null config_category_kind_typ) ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> c.category)
        ; Schema.field "title" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> c.title)
        ; Schema.field "fieldCount" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> List.length c.fields)
        ; Schema.field "fields"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null config_schema_field_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> c.fields)
        ]
  in
  let config_schema_document_typ =
    Schema.obj "ConfigSchemaDocument"
      ~fields:
        [ Schema.field "target" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.target)
        ; Schema.field "keeper" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.keeper)
        ; Schema.field "fileExists" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.file_exists)
        ; Schema.field "fileSha256" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.file_sha256)
        ; Schema.field "categories"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null config_schema_category_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.categories)
        ]
  in
  let config_schema_not_found_typ =
    Schema.obj "ConfigSchemaNotFound"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let config_schema_validation_failed_typ =
    Schema.obj "ConfigSchemaValidationFailed"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let config_schema_unavailable_typ =
    Schema.obj "ConfigSchemaUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let config_schema_result_typ = Schema.union "ConfigSchemaResult" in
  let csr_as_document = Schema.add_type config_schema_result_typ config_schema_document_typ in
  let csr_as_not_found =
    Schema.add_type config_schema_result_typ config_schema_not_found_typ
  in
  let csr_as_validation_failed =
    Schema.add_type config_schema_result_typ config_schema_validation_failed_typ
  in
  let csr_as_unavailable =
    Schema.add_type config_schema_result_typ config_schema_unavailable_typ
  in

  (* ---- 4. Query.taskHistoryPage types ---- *)
  let task_history_source_typ =
    Schema.enum "TaskHistorySource"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (task_history_source_name v) ~value:v)
           all_task_history_sources)
  in
  let task_history_source_state_typ =
    Schema.enum "TaskHistorySourceState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (task_history_source_state_name v) ~value:v)
           all_task_history_source_states)
  in
  let task_history_source_status_typ =
    Schema.obj "TaskHistorySourceStatus"
      ~fields:
        [ Schema.field "source" ~typ:(Schema.non_null task_history_source_typ) ~args:Arg.[]
            ~resolve:(fun _ ((src, _) : Task.History_page.source * Task.History_page.availability) ->
              src)
        ; Schema.field "state" ~typ:(Schema.non_null task_history_source_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, state) : Task.History_page.source * Task.History_page.availability) ->
              state)
        ]
  in
  let task_history_event_typ =
    Schema.obj "TaskHistoryEvent"
      ~fields:
        [ Schema.field "source" ~typ:(Schema.non_null task_history_source_typ) ~args:Arg.[]
            ~resolve:(fun _ (e : task_history_event_view) -> e.the_source)
        ; Schema.field "file" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : task_history_event_view) -> e.the_file)
        ; Schema.field "offset" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : task_history_event_view) -> e.the_offset)
        ; Schema.field "eventJson" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : task_history_event_view) -> e.the_event_json)
        ]
  in
  let task_history_page_typ =
    Schema.obj "TaskHistoryPage"
      ~fields:
        [ Schema.field "schema" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (_ : Task.History_page.page) -> "masc.task-history.page/v2")
        ; Schema.field "taskId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (p : Task.History_page.page) -> p.task_id)
        ; Schema.field "cursor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : Task.History_page.page) ->
              Option.map Task.History_page.cursor_to_string p.cursor)
        ; Schema.field "sources"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null task_history_source_status_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Task.History_page.page) -> p.sources)
        ; Schema.field "events"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null task_history_event_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Task.History_page.page) ->
              List.map decode_task_history_event p.events)
        ; Schema.field "nextCursor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : Task.History_page.page) ->
              Option.map Task.History_page.cursor_to_string p.next_cursor)
        ]
  in
  let task_history_invalid_request_typ =
    Schema.obj "TaskHistoryInvalidRequest"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let task_history_invalid_cursor_typ =
    Schema.obj "TaskHistoryInvalidCursor"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let task_history_source_changed_typ =
    Schema.obj "TaskHistorySourceChanged"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let task_history_invalid_event_typ =
    Schema.obj "TaskHistoryInvalidEvent"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : task_history_invalid_event_view) -> e.thie_detail)
        ; Schema.field "file" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : task_history_invalid_event_view) -> e.thie_file)
        ; Schema.field "offset" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : task_history_invalid_event_view) -> e.thie_offset)
        ]
  in
  let task_history_invalid_layout_typ =
    Schema.obj "TaskHistoryInvalidLayout"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : task_history_invalid_layout_view) -> e.thil_detail)
        ; Schema.field "entry" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : task_history_invalid_layout_view) -> e.thil_entry)
        ]
  in
  let task_history_unavailable_typ =
    Schema.obj "TaskHistoryUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let task_history_page_result_typ = Schema.union "TaskHistoryPageResult" in
  let thp_as_page = Schema.add_type task_history_page_result_typ task_history_page_typ in
  let thp_as_invalid_request =
    Schema.add_type task_history_page_result_typ task_history_invalid_request_typ
  in
  let thp_as_invalid_cursor =
    Schema.add_type task_history_page_result_typ task_history_invalid_cursor_typ
  in
  let thp_as_source_changed =
    Schema.add_type task_history_page_result_typ task_history_source_changed_typ
  in
  let thp_as_invalid_event =
    Schema.add_type task_history_page_result_typ task_history_invalid_event_typ
  in
  let thp_as_invalid_layout =
    Schema.add_type task_history_page_result_typ task_history_invalid_layout_typ
  in
  let thp_as_unavailable =
    Schema.add_type task_history_page_result_typ task_history_unavailable_typ
  in

  (* ---- 5. Query.taskInspection types ---- *)
  let task_deletion_cleanup_typ =
    Schema.enum "TaskDeletionCleanupState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (task_deletion_cleanup_name v) ~value:v)
           all_of_task_deletion_cleanup_enum)
  in
  let task_inspection_backlog_typ =
    Schema.obj "TaskInspectionBacklog"
      ~fields:
        [ Schema.field "schema" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (_ : task_inspection_found_view) -> "masc.task-inspection/v1")
        ; Schema.field "taskId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_found_view) -> v.tif_task_id)
        ; Schema.field "task" ~typ:(Schema.non_null task_typ) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_found_view) -> v.tif_task)
        ]
  in
  let task_inspection_archive_typ =
    Schema.obj "TaskInspectionArchive"
      ~fields:
        [ Schema.field "schema" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (_ : task_inspection_found_view) -> "masc.task-inspection/v1")
        ; Schema.field "taskId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_found_view) -> v.tif_task_id)
        ; Schema.field "task" ~typ:(Schema.non_null task_typ) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_found_view) -> v.tif_task)
        ]
  in
  let task_inspection_deletion_typ =
    Schema.obj "TaskInspectionDeletionRecorded"
      ~fields:
        [ Schema.field "schema" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (_ : task_inspection_deletion_view) -> "masc.task-inspection/v1")
        ; Schema.field "taskId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_deletion_view) -> v.tid_task_id)
        ; Schema.field "deletionId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_deletion_view) -> v.tid_deletion_id)
        ; Schema.field "requestedAt" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_deletion_view) -> v.tid_requested_at)
        ; Schema.field "cleanup" ~typ:(Schema.non_null task_deletion_cleanup_typ) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_deletion_view) -> v.tid_cleanup)
        ]
  in
  let task_inspection_not_observed_typ =
    Schema.obj "TaskInspectionNotObserved"
      ~fields:
        [ Schema.field "schema" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (_ : string) -> "masc.task-inspection/v1")
        ; Schema.field "taskId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (task_id : string) -> task_id)
        ]
  in
  let task_inspection_invalid_request_typ =
    Schema.obj "TaskInspectionInvalidRequest"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let task_inspection_unavailable_typ =
    Schema.obj "TaskInspectionUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let task_inspection_result_typ = Schema.union "TaskInspectionResult" in
  let ti_as_backlog = Schema.add_type task_inspection_result_typ task_inspection_backlog_typ in
  let ti_as_archive = Schema.add_type task_inspection_result_typ task_inspection_archive_typ in
  let ti_as_deletion =
    Schema.add_type task_inspection_result_typ task_inspection_deletion_typ
  in
  let ti_as_not_observed =
    Schema.add_type task_inspection_result_typ task_inspection_not_observed_typ
  in
  let ti_as_invalid_request =
    Schema.add_type task_inspection_result_typ task_inspection_invalid_request_typ
  in
  let ti_as_unavailable =
    Schema.add_type task_inspection_result_typ task_inspection_unavailable_typ
  in

  (* ---- Root Query fields ---- *)
  [ Schema.io_field "memoryDiff"
      ~typ:(Schema.non_null memory_diff_result_typ)
      ~args:
        Arg.
          [ Arg.arg "scope" ~typ:(Arg.non_null memory_diff_scope_arg_typ)
          ; Arg.arg "keeper" ~typ:Arg.string
          ; Arg.arg "window" ~typ:memory_diff_window_arg_typ
          ; Arg.arg "fromRev" ~typ:Arg.int
          ; Arg.arg "toRev" ~typ:Arg.int
          ]
      ~resolve:(fun info () scope keeper window from_rev to_rev ->
        match authorize info.ctx ~parent:"Query" ~field:"memoryDiff" with
        | Error err -> Error err
        | Ok auth ->
          (match
             parse_memory_diff_args ~reads_keeper:auth.reads_keeper ~scope ~keeper ~window
               ~from_rev ~to_rev
           with
           | Error err -> Error err
           | Ok (parsed_scope, parsed_range) ->
             let res =
               Domain_pool_ref.submit_io_or_inline ~name:"Graphql_ops_core.memoryDiff"
                 (fun () ->
                    Mdp.read_diff ~config:auth.config ~scope:parsed_scope ~range:parsed_range
                      ())
             in
             Ok
               (match res with
                | Ok (Mdp.World_diff wd) -> diff_as_world wd
                | Ok (Mdp.Keeper_diff kd) -> diff_as_keeper kd
                | Error detail -> diff_as_unavailable detail)))
  ; Schema.io_field "goalConfirmation"
      ~typ:(Schema.non_null goal_confirmation_result_typ)
      ~args:
        Arg.
          [ Arg.arg "goalId" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "expectedBasePath" ~typ:Arg.string
          ; Arg.arg "expectedMascRoot" ~typ:Arg.string
          ]
      ~resolve:(fun info () goal_id expected_base_path expected_masc_root ->
        match authorize info.ctx ~parent:"Query" ~field:"goalConfirmation" with
        | Error err -> Error err
        | Ok auth ->
          let outcome =
            Domain_pool_ref.submit_io_or_inline ~name:"Graphql_ops_core.goalConfirmation"
              (fun () ->
                 read_goal_confirmation ~config:auth.config ~operator_id:auth.operator_id
                   ~goal_id ~expected_base_path ~expected_masc_root)
          in
          Ok
            (match outcome with
             | Gco_ready ready -> gcr_as_ready ready
             | Gco_rejected detail -> gcr_as_rejected detail
             | Gco_invalid_workspace detail -> gcr_as_invalid_ws detail
             | Gco_workspace_mismatch detail -> gcr_as_mismatch_ws detail
             | Gco_store_unavailable u -> gcr_as_store_unavailable u
             | Gco_proof_backend_unavailable err ->
               gcr_as_proof_backend (Goal_verification.authority_backend_error_to_string err)))
  ; Schema.io_field "configSchema"
      ~typ:(Schema.non_null config_schema_result_typ)
      ~args:
        Arg.
          [ Arg.arg "target" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "keeper" ~typ:Arg.string
          ]
      ~resolve:(fun info () target keeper ->
        match authorize info.ctx ~parent:"Query" ~field:"configSchema" with
        | Error err -> Error err
        | Ok auth ->
          (match Csp.parse_target ~target:(Some target) ~keeper with
           | Error (_, msg) -> Error (Gql_field_error.Failed msg)
           | Ok parsed_target ->
             let res =
               Domain_pool_ref.submit_io_or_inline ~name:"Graphql_ops_core.configSchema"
                 (fun () ->
                    Csp.read ~base_path:auth.config.base_path ~target:parsed_target ())
             in
             Ok
               (match res with
                | Ok doc -> csr_as_document doc
                | Error (Csp.Not_found detail) -> csr_as_not_found detail
                | Error (Csp.Validation_failed detail) -> csr_as_validation_failed detail
                | Error (Csp.Store_unavailable detail) -> csr_as_unavailable detail)))
  ; Schema.io_field "taskHistoryPage"
      ~typ:(Schema.non_null task_history_page_result_typ)
      ~args:
        Arg.
          [ Arg.arg "taskId" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "limit" ~typ:(Arg.non_null Arg.int)
          ; Arg.arg "cursor" ~typ:Arg.string
          ]
      ~resolve:(fun info () task_id limit cursor ->
        match authorize info.ctx ~parent:"Query" ~field:"taskHistoryPage" with
        | Error err -> Error err
        | Ok auth ->
          let res =
            Domain_pool_ref.submit_io_or_inline ~name:"Graphql_ops_core.taskHistoryPage"
              (fun () ->
                 read_task_history_page ~config:auth.config ~task_id ~limit ~cursor)
          in
          Ok
            (match res with
             | Ok page -> thp_as_page page
             | Error Task.History_page.Invalid_request ->
               thp_as_invalid_request "task_id and a positive page limit are required"
             | Error Task.History_page.Invalid_cursor ->
               thp_as_invalid_cursor "invalid_task_history_cursor"
             | Error Task.History_page.Source_changed ->
               thp_as_source_changed "task_history_source_changed"
             | Error (Task.History_page.Invalid_event { file; offset }) ->
               thp_as_invalid_event
                 { thie_detail = "task_history_invalid_event"
                 ; thie_file = file
                 ; thie_offset = offset
                 }
             | Error (Task.History_page.Invalid_layout { entry }) ->
               thp_as_invalid_layout
                 { thil_detail = "task_history_invalid_layout"; thil_entry = entry }
             | Error Task.History_page.Source_unavailable ->
               thp_as_unavailable "task_history_unavailable"))
  ; Schema.io_field "taskInspection"
      ~typ:(Schema.non_null task_inspection_result_typ)
      ~args:Arg.[ Arg.arg "taskId" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () task_id ->
        match authorize info.ctx ~parent:"Query" ~field:"taskInspection" with
        | Error err -> Error err
        | Ok auth ->
          let outcome =
            Domain_pool_ref.submit_io_or_inline ~name:"Graphql_ops_core.taskInspection"
              (fun () -> read_task_inspection ~config:auth.config ~task_id)
          in
          Ok
            (match outcome with
             | Tio_backlog v -> ti_as_backlog v
             | Tio_archive v -> ti_as_archive v
             | Tio_deletion_recorded v -> ti_as_deletion v
             | Tio_not_observed tid -> ti_as_not_observed tid
             | Tio_invalid_request detail -> ti_as_invalid_request detail
             | Tio_unavailable detail -> ti_as_unavailable detail))
  ]
;;
