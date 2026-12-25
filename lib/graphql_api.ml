module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)
module StringSet = Set.Make (String)
open Graphql_goal_activity
module Tool_quality = Dashboard_http_tool_quality

type response_status = [ `OK | `Bad_request ]

type response = {
  status : response_status;
  body : string;
}

type http_payload =
  | Response_json of Yojson.Basic.t
  | Response_error_body of string
  | Response_preencoded of Graphql_response_cache.preencoded_response

type http_response = {
  http_status : response_status;
  http_payload : http_payload;
  has_data : bool;
  has_errors : bool;
}

let max_query_depth = Graphql_schema_meta.max_query_depth
let validated_doc_cache_max_entries = 128
let validated_doc_cache_max_query_bytes = 32_768

(* The fields from here to [execution] run on a pool domain
   ([Graphql_execution.create]'s [pool_fields]). What a Goal, a Task, a review
   run and a Keeper reach from each other comes from the goal store, the
   backlog, the task history and the run ledgers on disk, from registries held
   in an atomic, and from the approval queue behind its lock. One holder of
   that lock waits for the pool: the queue's load when the server starts. The
   tool calls that wait for an answer are behind a lock nobody holds while
   waiting, and the approval stances are held in an atomic. A field added below
   them that reaches state of the main domain breaks that. *)
let goals_query_field =
  Schema.io_field "goals"
    ~typ:(Schema.non_null Graphql_planning.goals_result_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"goals" with
      | Error msg -> Error msg
      | Ok live -> (
          match Lazy.force live.Graphql_request_context.pending_approvals_lookup with
          | Error err -> Ok (Graphql_planning.goals_as_approval_queue_unavailable err)
          | Ok pending_approvals -> (
              match Graphql_request_context.load_goals_memoized live with
              | Error unavailable ->
                  Ok (Graphql_planning.goals_as_store_unavailable unavailable)
              | Ok { Graphql_request_context.mg_goals = goals; _ } -> (
                  match Lazy.force live.Graphql_request_context.goal_links_lookup with
                  | Error detail ->
                      Ok
                        (Graphql_planning.goals_as_task_links_unavailable { Graphql_goal_ledgers.detail; goals })
                  | Ok _table ->
                      Ok
                        (Graphql_planning.goals_as_snapshot
                           {
                             Graphql_planning.generated_at = Masc_domain.now_iso ();
                             goals;
                             pending_approvals_total =
                               List.length pending_approvals;
                             rollup = Goal_store.compute_rollup goals;
                           })))))

let tasks_query_field =
  Schema.io_field "tasks"
    ~typ:(Schema.non_null Graphql_planning.tasks_result_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"tasks" with
      | Error msg -> Error msg
      | Ok live ->
          (match Graphql_request_context.load_tasks_memoized live with
           | Error detail -> Ok (Graphql_planning.tasks_as_backlog_unavailable detail)
           | Ok mt ->
               Ok
                 (Graphql_planning.tasks_as_snapshot
                    {
                      Graphql_planning.ts_generated_at = Masc_domain.now_iso ();
                      ts_tasks = mt.Graphql_goal_ledgers.mt_tasks;
                      ts_backlog = Graphql_planning.compute_task_backlog_counts mt.Graphql_goal_ledgers.mt_tasks;
                    })))

let planning_query_field =
  Schema.io_field "planning"
    ~typ:(Schema.non_null Graphql_planning.planning_result_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"planning" with
      | Error msg -> Error msg
      | Ok live ->
          (match Graphql_planning.load_planning_cached live.Graphql_request_context.workspace_config with
           | Ok (snapshot, Some stamp) ->
               Graphql_request_context.record_backing_stamp live stamp;
               Ok (Graphql_planning.planning_as_snapshot snapshot)
           | Ok (snapshot, None) ->
               Graphql_request_context.taint_response_cache live;
               Ok (Graphql_planning.planning_as_snapshot snapshot)
           | Error unavailable ->
               Graphql_request_context.taint_response_cache live;
               Ok (Graphql_planning.planning_as_unavailable unavailable)))

let keeper_groups_query_field =
  Schema.io_field "keeperGroups"
    ~typ:(Schema.non_null Graphql_keeper_groups.keeper_groups_result_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match
        Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperGroups"
      with
      | Error msg -> Error msg
      | Ok live ->
          (match Graphql_nodes.read_keeper_groups live with
           | Ok kg -> Ok (Graphql_keeper_groups.keeper_groups_as_snapshot kg.Graphql_request_context.mkg_snapshot)
           | Error detail ->
               Ok (Graphql_keeper_groups.keeper_groups_as_unavailable detail)))

let verification_runs_query_field =
  Schema.io_field "verificationRuns"
    ~typ:(Schema.non_null Graphql_verification_run_lists.verification_runs_result_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match
        Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"verificationRuns"
      with
      | Error msg -> Error msg
      | Ok live ->
          (match Graphql_nodes.read_verification_runs live with
           | Ok mvr ->
               Ok
                 (Graphql_verification_run_lists.verification_runs_as_snapshot
                    {
                      Graphql_verification_runs.vr_generated_at = Masc_domain.now_iso ();
                      vr_runs = mvr.Graphql_request_context.mvr_runs;
                    })
           | Error detail ->
               Ok (Graphql_verification_run_lists.verification_runs_as_unavailable detail)))

let verification_rocq_query_field =
  Schema.io_field "verificationRocq"
    ~typ:(Schema.non_null (Graphql_rocq.snapshot_type ()))
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"verificationRocq" with
      | Error msg -> Error msg
      | Ok live ->
          Graphql_request_context.memoize "verification_rocq" live.Graphql_request_context.verification_rocq_cache (fun () ->
            let now = Time_compat.now () in
            match Time_codec.rfc3339_of_unix_checked now with
            | Error _ -> Error "Verification clock outside RFC 3339 range"
            | Ok generated_at ->
              let report = lazy (
                Graphql_request_context.observe_memo_load "rocq_report";
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () -> Dashboard_rocq.snapshot_at ~now))
              in
              Ok Graphql_rocq.{ generated_at; report })
          |> Result.map_error Gql_field_error.failed)

let goal_verification_runs_query_field =
  Schema.io_field "goalVerificationRuns"
    ~typ:(Schema.non_null Graphql_verification_run_lists.goal_verification_runs_snapshot_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match
        Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
          ~field:"goalVerificationRuns"
      with
      | Error msg -> Error msg
      | Ok live ->
          Ok
            {
              Graphql_verification_run_lists.gvr_generated_at = Masc_domain.now_iso ();
              gvr_rows = (Graphql_request_context.load_goal_verification_runs_memoized live).Graphql_request_context.mgvr_rows;
            })

let mcp_clients_query_field =
  Schema.io_field "mcpClients"
    ~typ:(Schema.non_null Graphql_mcp_clients.mcp_clients_snapshot_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"mcpClients" with
      | Error msg -> Error msg
      | Ok live ->
          Ok
            (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
               (fun () ->
                 let rows, read_failures =
                   Workspace.get_active_agent_sources_observed
                     live.Graphql_request_context.workspace_config
                 in
                 let sorted =
                   List.sort
                     (fun ((a : Masc_domain.agent), _)
                          ((b : Masc_domain.agent), _) ->
                       String.compare a.name b.name)
                     rows
                 in
                 {
                   Graphql_mcp_clients.mcp_generated_at = Masc_domain.now_iso ();
                   mcp_clients = sorted;
                   mcp_read_failures = read_failures;
                 })))

let keeper_tool_approvals_query_field =
  Schema.io_field "keeperToolApprovals"
    ~typ:
      (Schema.non_null
         (Schema.list (Schema.non_null Graphql_tool_approvals.keeper_tool_approval_typ)))
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match
        Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
          ~field:"keeperToolApprovals"
      with
      | Error msg -> Error msg
      | Ok live -> Graphql_tool_approvals.visible_keeper_tool_approvals live)

let keeper_tool_approval_modes_query_field =
  Schema.io_field "keeperToolApprovalModes"
    ~typ:(Schema.non_null Graphql_tool_approvals.keeper_tool_approval_modes_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      match
        Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
          ~field:"keeperToolApprovalModes"
      with
      | Error msg -> Error msg
      | Ok live -> Graphql_tool_approvals.visible_keeper_tool_approval_modes live)

let execution =
  Graphql_execution.create ~introspection:Graphql_request_context.Introspection_only
    ~query_name:"Query" ~mutation_name:"Mutation"
    ~mutations:
      (Graphql_mounted_fields.patchbay_mutation_fields @ Graphql_mounted_fields.storage_mutation_fields @ Graphql_mounted_fields.wiki_bundle.mutation_fields
      @ Graphql_mounted_fields.web_push_mutation_fields)
    ~pool_fields:
      (Graphql_mounted_fields.keepers_query_fields @ Graphql_mounted_fields.patchbay_query_fields @ Graphql_mounted_fields.lane_addons_bundle.pool_fields
      @ Graphql_mounted_fields.gate_bundle.pool_fields
      @ [ Graphql_mounted_fields.world_memory_and_skills_fields.world_memory_field
        ; Graphql_mounted_fields.runtime_resolved_query_field
        ; Graphql_mounted_fields.dashboard_shell_field
        ; Graphql_mounted_fields.host_disk_field
        ; goals_query_field
        ; tasks_query_field
        ; planning_query_field
        ; keeper_groups_query_field
        ; verification_runs_query_field
        ; verification_rocq_query_field
        ; goal_verification_runs_query_field
        ; mcp_clients_query_field
        ; keeper_tool_approvals_query_field
        ; keeper_tool_approval_modes_query_field
        ])
    ~read_first_fields:[ Graphql_mounted_fields.models_metrics_query_field ]
    ([ Schema.io_field "node"
        ~typ:Graphql_nodes.node_typ
        ~args:Arg.[ Arg.arg "id" ~typ:(Arg.non_null Arg.guid) ]
        ~resolve:(fun info () raw_id ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"node" with
          | Error msg -> Error msg
          | Ok _ ->
              (* An id that names no Node object is [null] for every caller:
                 it names no type whose check could refuse it. *)
              (match Graphql_node_ref.decode raw_id with
               | None -> Ok None
               | Some node_ref -> Graphql_mounted_fields.refetch_node info.ctx node_ref))
    ; planning_query_field
    ; goals_query_field
    ; keeper_groups_query_field
    ; verification_runs_query_field
    ; Schema.io_field "graphqlHiveStatus"
        ~doc:
          "The [graphql_hive] settings, where this server's schema publish \
           stands, and where its usage report stands. Operator only."
        ~typ:(Schema.non_null (Graphql_hive_status.status_type ()))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"graphqlHiveStatus" with
          | Error msg -> Error msg
          | Ok _live -> Ok (Graphql_hive_status.snapshot ()))
    ; verification_rocq_query_field
    ; Schema.io_field "verificationEvidence"
        ~doc:
          "One verification request's submitted evidence, read as the operator \
           the caller is. Both ids must name exactly one request."
        ~typ:(Schema.non_null Graphql_verification_evidence.verification_evidence_typ)
        ~args:
          Arg.
            [ Arg.arg "taskId" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "verificationId" ~typ:(Arg.non_null Arg.string)
            ]
        ~resolve:(fun info () task_id verification_id ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"verificationEvidence"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* Reads the request record and its filed bodies. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                (fun () ->
                  Workspace_verification_operator_evidence.inspect
                    ~base_path:live.Graphql_request_context.workspace_config.base_path
                    ~operator_id:
                      (Auth_gate.actor_of_principal
                         live.Graphql_request_context.caller.Auth_gate.principal)
                    ~task_id ~verification_id)
              |> Result.map_error Gql_field_error.failed)
    ; Schema.io_field "verificationSummary"
        ~typ:(Schema.non_null Graphql_verification_evidence.verification_summary_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"verificationSummary"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* [Verification_summary.read] shares [Verification_requests_page]'s
                 single-flight listing and offloads uncached walks to the domain
                 pool after coalescing concurrent callers. *)
              Ok
                (match
                   Verification_summary.read
                     ~base_path:live.Graphql_request_context.workspace_config.base_path
                 with
                 | Error detail ->
                     Graphql_verification_evidence.verification_summary_as_unavailable detail
                 | Ok summary ->
                     Graphql_verification_evidence.verification_summary_as_snapshot
                       {
                         Graphql_verification_evidence.vs_generated_at = Masc_domain.now_iso ();
                         vs_summary = summary;
                         vs_fd_observation = Keeper_fd_pressure.observation ();
                       }))
    ; Graphql_mounted_fields.world_memory_and_skills_fields.verification_requests_field
    ; goal_verification_runs_query_field
    ; Schema.io_field "laneRuns"
        ~doc:
          "The newest runs retained by the exact output, Task verification and \
           Goal verification registries, newest first. limit defaults to 50 \
           and is at most 200."
        ~typ:(Schema.non_null (Schema.list (Schema.non_null Graphql_lane_runs.lane_run_typ)))
        ~args:
          Arg.
            [ Arg.arg "limit" ~typ:Arg.int
            ; Arg.arg "laneId" ~typ:Arg.string
            ; Arg.arg "runKind" ~typ:Graphql_lane_runs.lane_run_kind_arg_typ
            ; Arg.arg "status" ~typ:Graphql_lane_runs.lane_run_status_filter_arg_typ
            ; Arg.arg "cursor" ~typ:Arg.string
            ]
        ~resolve:(fun info () limit lane_id run_kind status cursor ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"laneRuns" with
          | Error msg -> Error msg
          | Ok live ->
              Graphql_lane_runs.select_lane_runs_page live ~limit ~lane_id ~run_kind ~status ~cursor
              |> Result.map (fun page -> page.Graphql_lane_runs.lrp_runs))
    ; Schema.io_field "laneRunsPage"
        ~doc:
          "Paged view of retained exact output, Task verification and Goal \
           verification runs with total count, hasMore, and opaque keyset \
           cursor."
        ~typ:(Schema.non_null Graphql_lane_runs.lane_run_page_typ)
        ~args:
          Arg.
            [ Arg.arg "limit" ~typ:Arg.int
            ; Arg.arg "laneId" ~typ:Arg.string
            ; Arg.arg "runKind" ~typ:Graphql_lane_runs.lane_run_kind_arg_typ
            ; Arg.arg "status" ~typ:Graphql_lane_runs.lane_run_status_filter_arg_typ
            ; Arg.arg "cursor" ~typ:Arg.string
            ]
        ~resolve:(fun info () limit lane_id run_kind status cursor ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"laneRunsPage"
          with
          | Error msg -> Error msg
          | Ok live ->
              Graphql_lane_runs.select_lane_runs_page live ~limit ~lane_id ~run_kind ~status ~cursor)
    ; Schema.io_field "laneRun"
        ~doc:
          "Detail view with exact input/output payloads and payload \
           availability for one retained standalone lane run."
        ~typ:(Schema.non_null Graphql_lane_runs.lane_run_detail_result_typ)
        ~args:Arg.[ Arg.arg "runId" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () run_id ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"laneRun" with
          | Error msg -> Error msg
          | Ok live -> (
              let run_id = String.trim run_id in
              if String.equal run_id "" then
                Error (Gql_field_error.Failed "runId is required")
              else
                let snapshot = Graphql_lane_runs.load_lane_runs_memoized live in
                match Graphql_lane_runs.lookup_lane_run snapshot ~run_id with
                | Retained_lane_runs.Lookup_not_found ->
                    Ok (Graphql_lane_runs.lane_run_detail_as_not_found run_id)
                | Retained_lane_runs.Lookup_ambiguous ->
                    Ok
                      (Graphql_lane_runs.lane_run_detail_as_ambiguous
                         ( run_id
                         , "multiple standalone run registries contain " ^ run_id
                         ))
                | Retained_lane_runs.Lookup_found run ->
                    Ok
                      (Graphql_lane_runs.lane_run_detail_as_found
                         { Graphql_lane_runs.lrdf_generated_at = snapshot.Graphql_request_context.mlr_generated_at
                         ; lrdf_run = Retained_lane_runs.row run
                         ; lrdf_payload = Retained_lane_runs.payload_of run
                         })))
    ; Graphql_mounted_fields.runtime_observables_field
    ; Schema.io_field "repositories"
        ~typ:(Schema.non_null (Schema.list (Schema.non_null Graphql_repositories.repository_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"repositories" with
          | Error msg -> Error msg
          | Ok live ->
              Graphql_repositories.read_repository_rows ~base_path:live.Graphql_request_context.workspace_config.base_path
              |> Result.map_error Gql_field_error.failed)
    ; mcp_clients_query_field
    ; Schema.io_field "workspaceMemoryLedger"
        ~typ:(Schema.non_null Graphql_workspace_memory.workspace_memory_ledger_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"workspaceMemoryLedger"
          with
          | Error msg -> Error msg
          | Ok live -> (
              let base_path = live.Graphql_request_context.workspace_config.base_path in
              let now = Time_compat.now () in
              let state = Atomic.get Graphql_workspace_memory.workspace_memory_ledger_cache in
              match StringMap.find_opt base_path state.Graphql_workspace_memory.wmc_entries with
              | Some entry when Graphql_workspace_memory.is_workspace_memory_entry_live ~now entry ->
                  Graphql_request_context.record_backing_stamp live
                    (Graphql_request_context.Stamp_workspace_memory_ledger
                       {
                         base_path;
                         gen = state.Graphql_workspace_memory.wmc_gen;
                         entry_id = entry.Graphql_workspace_memory.wm_entry_id;
                       });
                  Ok entry.Graphql_workspace_memory.wm_value
              | Some _ | None -> (
                  (* Reads the ledger file and every Keeper memory store. *)
                  let loaded =
                    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                      (fun () ->
                        let start_gen =
                          (Atomic.get Graphql_workspace_memory.workspace_memory_ledger_cache).Graphql_workspace_memory.wmc_gen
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
                                let entry_id = Graphql_request_context.next_backing_entry_id () in
                                let sweep_now = Time_compat.now () in
                                let committed =
                                  Graphql_workspace_memory.atomic_update_workspace_memory_cache_committed
                                    Graphql_workspace_memory.workspace_memory_ledger_cache (fun cur ->
                                      if cur.Graphql_workspace_memory.wmc_gen <> start_gen then None
                                      else
                                        match
                                          StringMap.find_opt base_path
                                            cur.Graphql_workspace_memory.wmc_entries
                                        with
                                        | Some existing
                                          when Graphql_workspace_memory.is_workspace_memory_entry_live
                                                 ~now:sweep_now existing
                                               && existing.Graphql_workspace_memory.wm_cached_at
                                                  > read_started_at ->
                                            None
                                        | Some _ | None ->
                                            Some
                                              {
                                                Graphql_workspace_memory.wmc_gen = cur.Graphql_workspace_memory.wmc_gen;
                                                wmc_entries =
                                                  Graphql_workspace_memory.insert_bounded_workspace_memory_cache
                                                    ~now:sweep_now base_path
                                                    {
                                                      Graphql_workspace_memory.wm_cached_at =
                                                        read_started_at;
                                                      wm_entry_id = entry_id;
                                                      wm_value = view;
                                                    }
                                                    cur.Graphql_workspace_memory.wmc_entries;
                                              })
                                in
                                if committed then
                                  Some
                                    (Graphql_request_context.Stamp_workspace_memory_ledger
                                       { base_path; gen = start_gen; entry_id })
                                else None)
                              else None
                            in
                            Ok (view, stamp))
                  in
                  match loaded with
                  | Error err ->
                      Graphql_request_context.taint_response_cache live;
                      Error (Gql_field_error.Failed err)
                  | Ok (view, Some stamp) ->
                      Graphql_request_context.record_backing_stamp live stamp;
                      Ok view
                  | Ok (view, None) ->
                      Graphql_request_context.taint_response_cache live;
                      Ok view)))
    ; keeper_tool_approvals_query_field
    ; Schema.io_field "keeperLateApprovalAttempts"
        ~typ:(Schema.non_null Graphql_tool_approvals.keeper_late_approval_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperLateApprovalAttempts"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* The late-approval store holds the projection in memory: no
                 file is read here, so this stays off the I/O pool. *)
              (match
                 Keeper_late_approval.uncertain_attempts
                   (Keeper_late_approval.shared ())
                   ~base_path:live.Graphql_request_context.workspace_config.base_path
               with
               | Ok attempts -> Ok (Graphql_tool_approvals.late_approval_as_attempts attempts)
               | Error (Keeper_late_approval.Corrupt_journal _) ->
                   Ok (Graphql_tool_approvals.late_approval_as_unavailable Graphql_tool_approvals.Laur_corrupt_journal)
               | Error (Keeper_late_approval.Journal_unavailable _) ->
                   Ok (Graphql_tool_approvals.late_approval_as_unavailable Graphql_tool_approvals.Laur_journal_unavailable)))
    ; Schema.io_field "prompts"
        ~typ:(Schema.non_null Graphql_prompts.prompt_catalog_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"prompts" with
          | Error msg -> Error msg
          | Ok _live ->
              (* Resolving every prompt reads its markdown file, so the
                 listing runs on the I/O pool. *)
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     {
                       Graphql_prompts.pc_prompts = Prompt_registry.list_prompt_items ();
                       pc_held_back = Prompt_registry.held_back_overrides ();
                     })))
    ; keeper_tool_approval_modes_query_field
    ; Schema.io_field "boardHearths"
        ~typ:(Schema.non_null (Schema.list (Schema.non_null Graphql_mounted_fields.board_hearth_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"boardHearths" with
          | Error msg -> Error msg
          | Ok live -> Graphql_mounted_fields.read_board_hearths live)
    ; Schema.io_field "asyncRequests"
        ~typ:(Schema.non_null Graphql_keeper_waits.async_requests_observation_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"asyncRequests"
          with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.Graphql_request_context.workspace_config.base_path in
              (match
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     Keeper_msg_async.read_durable_active_inventory ~base_path)
               with
               | Error failure ->
                   Ok (Graphql_keeper_waits.async_observation_as_unavailable
                         (Graphql_keeper_waits.async_inventory_failure_of failure))
               | Ok (inventory : Keeper_msg_async.durable_active_inventory) ->
                   (* Ownership reads the rows of this process under an Eio mutex, so
                      it runs here on the request fiber, not on the I/O pool. *)
                   let ownership_of =
                     Keeper_msg_async.worker_ownership_resolver ~base_path
                       inventory.entries
                   in
                   (* NDT-OK: wall-clock feeds only the presented elapsed
                      seconds of requests still in flight. *)
                   let now = Time_compat.now () in
                   Ok (Graphql_keeper_waits.async_observation_as_ready
                         { Graphql_keeper_waits.arr_requests =
                             List.map
                               (fun entry ->
                                 { Graphql_keeper_waits.ar_entry = entry
                                 ; ar_ownership = ownership_of entry
                                 ; ar_now = now
                                 })
                               inventory.entries
                         ; arr_record_errors =
                             List.length inventory.record_errors
                         })))
    ; Graphql_mounted_fields.runtime_resolved_query_field
    ; Schema.io_field "modelSettings"
        ~typ:(Schema.non_null Graphql_runtime_config.model_types.settings)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"modelSettings"
          with
          | Error msg -> Error msg
          | Ok live ->
              let config = live.Graphql_request_context.workspace_config in
              let described = Lane_addon_inventory.described_jobs ~config in
              (* Reads runtime.toml and the login file of each account, so it
                 runs on the I/O pool. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                Models_view.load ~now:(Time_compat.now ()) ~config ~described)
              |> Result.map (fun view ->
                Graphql_models.{ generated_at = Masc_domain.now_iso (); view })
              |> Result.map_error Gql_field_error.failed)
    ; Schema.io_field "modelConnections"
        ~typ:(Schema.non_null Graphql_runtime_config.model_types.connections)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"modelConnections"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* Reads login files on the I/O pool and asks the model servers
                 of this computer for their lists. *)
              Models_view.settings ()
              |> Result.map
                   (Models_connect_view.load
                      ~base_path:live.Graphql_request_context.workspace_config.base_path)
              |> Result.map_error Gql_field_error.failed)
    ; Schema.io_field "personIntegrations"
        ~typ:
          (Schema.non_null (Schema.list (Schema.non_null Graphql_integrations.person_integration_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"personIntegrations"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* Reads runtime.toml; an unreadable file is the error. *)
              Person_integrations_view.load
                ~base_path:live.Graphql_request_context.workspace_config.base_path
              |> Result.map_error Gql_field_error.failed)
    ; Schema.io_field "personalKeepers"
        ~typ:
          (Schema.non_null (Schema.list (Schema.non_null Graphql_integrations.personal_keeper_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"personalKeepers"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* The Keepers of the person the caller is, read from the
                 authorization state of the request. The gate has refused a
                 service already; the match names it all the same. *)
              (match live.Graphql_request_context.authz_state, live.Graphql_request_context.caller.Auth_gate.principal with
               | None, (Authz_types.Principal.Human _ | Authz_types.Principal.Service _) ->
                   Error
                     (Gql_field_error.Failed
                        "Query.personalKeepers needs the authorization state, which this entry point did not supply")
               | Some _, Authz_types.Principal.Service _ ->
                   Error (Gql_field_error.Forbidden "only a person owns Keepers")
               | Some state, Authz_types.Principal.Human user_id ->
                   Ok (Personal_keepers_view.load state user_id)))
    ; Schema.io_field "providerAccounts"
        ~typ:(Schema.non_null Graphql_accounts.provider_accounts_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"providerAccounts"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* The accounts and Runtimes of the person the caller is. The
                 gate has refused a service already; the match names it all
                 the same. *)
              (match live.Graphql_request_context.authz_state, live.Graphql_request_context.caller.Auth_gate.principal with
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
                        ~base_path:live.Graphql_request_context.workspace_config.base_path state user_id
                    with
                    | Ok view -> Ok view
                    | Error error ->
                        Error
                          (Gql_field_error.Failed
                             (Provider_accounts_view.error_message error)))))
    ; Schema.io_field "runtimeAccounts"
        ~typ:(Schema.non_null (Schema.list (Schema.non_null Graphql_accounts.runtime_account_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"runtimeAccounts"
          with
          | Error msg -> Error msg
          | Ok _live ->
              (* Reads the runtime snapshot, the quota cells and the usage
                 table held in memory. No file is read. Each program of a
                 client is looked for once, by its path, so this does not go
                 to the I/O pool. *)
              let view = Runtime_accounts_view.load ~now:(Time_compat.now ()) in
              Ok
                (List.map
                   (fun account ->
                     { Graphql_accounts.ra_since = view.Runtime_accounts_view.since
                     ; ra_account = account
                     })
                   view.Runtime_accounts_view.accounts))
    ; Schema.io_field "presets"
        ~typ:(Schema.non_null Graphql_presets.presets_listing_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"presets" with
          | Error msg -> Error msg
          | Ok live ->
              (* Loads every saved preset to list it, so it runs on the I/O pool. *)
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     Prompt_preset.list
                       ~base_path:live.Graphql_request_context.workspace_config.base_path)))
    ; Schema.io_field "preset"
        ~typ:(Schema.non_null Graphql_presets.preset_detail_result_typ)
        ~args:Arg.[ Arg.arg "name" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () raw_name ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"preset" with
          | Error msg -> Error msg
          | Ok live ->
              let name = String.trim raw_name in
              if String.equal name "" then
                Error (Gql_field_error.Failed "name is required")
              else if not (Prompt_preset.is_valid_name name) then
                Error (Gql_field_error.Failed ("invalid preset name: " ^ raw_name))
              else
                let base_path = live.Graphql_request_context.workspace_config.base_path in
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
                        Ok (Graphql_presets.preset_detail_as_not_found missing)
                    | Prompt_preset.Preset_unavailable { name; reason } ->
                        Ok (Graphql_presets.preset_detail_as_unavailable (name, reason))
                    | Prompt_preset.Preset_loaded snapshot ->
                        let pdf_directory =
                          Prompt_preset.source_directory ~base_path snapshot
                        in
                        let pdf_saved_settings =
                          Prompt_preset.matches_saved_settings ~base_path
                            snapshot
                        in
                        let pdf_jobs_back_to_default =
                          Prompt_preset.jobs_back_to_default ~base_path snapshot
                          |> Result.to_option
                        in
                        let pdf_prompt_files =
                          List.map
                            (fun (entry : Prompt_override_persistence.entry) ->
                              let resolved =
                                Prompt_registry.resolve_prompt entry.key
                              in
                              { Graphql_presets.ppf_key = entry.key
                              ; ppf_path = resolved.Prompt_registry.file_path
                              ; ppf_source = resolved.Prompt_registry.source
                              })
                            snapshot.prompt_overrides
                        in
                        let pdf_default_prompts =
                          Prompt_preset.compare_defaults snapshot
                        in
                        Ok
                          (Graphql_presets.preset_detail_as_found
                             { Graphql_presets.pdf_snapshot = snapshot
                             ; pdf_directory
                             ; pdf_saved_settings
                             ; pdf_jobs_back_to_default
                             ; pdf_prompt_files
                             ; pdf_default_prompts
                             })))
    ; Graphql_mounted_fields.world_memory_and_skills_fields.skills_field
    ; Schema.io_field "runtimeMetrics"
        ~typ:(Schema.non_null Graphql_runtime_metrics.runtime_metrics_observation_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"runtimeMetrics"
          with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.Graphql_request_context.workspace_config.base_path in
              (* Shares single-flight kept cursors with REST/model-metrics
                 readers and offloads the actual scan onto the pool after
                 coalescing concurrent callers. *)
              (match Runtime_metrics_history.history_now ~base_path with
               | _, Model_inference_metrics.Runtime_history_unavailable error ->
                   Ok (Graphql_runtime_metrics.runtime_metrics_as_unavailable error)
               | observed_at, Runtime_history_ready ready ->
                   Ok
                     (Graphql_runtime_metrics.runtime_metrics_as_ready
                        { Graphql_runtime_metrics.rmr_observed_at = observed_at; rmr_history = ready })))
    ; Schema.io_field "gateConnectors"
        ~typ:
          (Schema.non_null
             (Schema.list (Schema.non_null Graphql_gate_connectors.gate_connector_typ)))
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"gateConnectors"
          with
          | Error msg -> Error msg
          | Ok _live ->
              (* A reading of a connector with rows reads the binding store
                 and the audit tail, so it runs on the I/O pool. The order is
                 the registry's. *)
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     List.map
                       (Channel_gate_connector.read_connector
                          ~audit_limit:Graphql_gate_connectors.gate_connector_audit_limit)
                       (Channel_gate_connector.all ()))))
    ; Schema.io_field "gateConnectorNames"
        ~typ:(Schema.non_null Graphql_gate_connectors.gate_connector_names_typ)
        ~args:
          Arg.
            [ Arg.arg "connector" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "scope"
                ~typ:(Arg.non_null Graphql_gate_connectors.gate_connector_name_scope_arg_typ)
            ; Arg.arg "afterId" ~typ:Arg.string
            ; Arg.arg "limit" ~typ:Arg.int
            ]
        ~resolve:(fun info () connector scope after_id limit ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"gateConnectorNames"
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
                    let base_dir = live.Graphql_request_context.workspace_config.base_path in
                    let keeper_scope =
                      Graphql_gate_connectors.keeper_scope_of_gate_connector_name_scope scope
                    in
                    let after_id = Option.bind after_id Graphql_gate_connectors.non_blank in
                    let limit =
                      Option.value
                        ~default:Keeper_connector_names.default_page_limit limit
                      |> max 1
                      |> min Keeper_connector_names.max_page_limit
                    in
                    Ok
                      (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                         (fun () ->
                           { Graphql_gate_connectors.gcn_connector_id = connector
                           ; gcn_scope = scope
                           ; gcn_after_id = after_id
                           ; gcn_page =
                               Keeper_connector_names.page
                                 (Keeper_connector_names.entries ~base_dir
                                    ~connector ~scope:keeper_scope)
                                 ~after_id ~limit
                           }))))
    ; Schema.io_field "gateSlackAppChannels"
        ~doc:
          "The channels the Keeper's own Slack app is in, by name, as the app \
           learned them since it last opened. Empty while no app of the \
           Keeper has opened. A channel whose name Slack did not give is not \
           listed."
        ~typ:
          (Schema.non_null
             (Schema.list (Schema.non_null Graphql_gate_connectors.gate_connector_name_mapping_typ)))
        ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () keeper ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"gateSlackAppChannels"
          with
          | Error msg -> Error msg
          | Ok _ ->
              Ok
                (Keeper_slack_channel_names.channels
                   ~keeper_name:(String.trim keeper)))
    ; Schema.io_field "keeperBoardAttention"
        ~typ:(Schema.non_null Graphql_keeper_waits.keeper_board_attention_typ)
        ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () keeper ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperBoardAttention"
          with
          | Error msg -> Error msg
          | Ok live -> (
              (* The route judges the Keeper's private-read right before it
                 looks at the name. *)
              match live.Graphql_request_context.reads_keeper with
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
                             ~base_path:live.Graphql_request_context.workspace_config.base_path
                             ~keeper_names:[ keeper ]))))
    ; Schema.io_field "keeperWaitingInventory"
        ~typ:(Schema.non_null Graphql_keeper_waits.keeper_waiting_inventory_typ)
        ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () keeper ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperWaitingInventory"
          with
          | Error msg -> Error msg
          | Ok live ->
              Graphql_keeper_waits.read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                  Server_keeper_waiting_inventory.keeper_summary_for_keeper
                    live.Graphql_request_context.workspace_config ~keeper_name:keeper))
    ; Schema.io_field "keeperToolStats"
        ~typ:(Schema.non_null Graphql_keeper_records.keeper_tool_stats_typ)
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "windowHours" ~typ:Arg.int
            ]
        ~resolve:(fun info () keeper window_hours ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperToolStats"
          with
          | Error msg -> Error msg
          | Ok live ->
              Graphql_keeper_waits.read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                  Keeper_tool_stats.read
                    ~masc_root:(Workspace.masc_dir live.Graphql_request_context.workspace_config)
                    ~keeper_name:keeper
                    ~window_hours:
                      (Keeper_tool_stats.clamp_window_hours
                         (Option.value
                            ~default:Keeper_tool_stats.default_window_hours
                            window_hours))))
    ; Schema.io_field "keeperToolCalls"
        ~typ:(Schema.non_null Graphql_keeper_records.keeper_tool_calls_typ)
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "limit" ~typ:Arg.int
            ]
        ~resolve:(fun info () keeper limit ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperToolCalls"
          with
          | Error msg -> Error msg
          | Ok live -> (
              let limit =
                Option.value ~default:Keeper_tool_call_view.default_limit limit
                |> max 1
                |> min Keeper_tool_call_view.max_limit
              in
              match
                Graphql_keeper_waits.read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                    Keeper_tool_call_view.read_page ~config:live.Graphql_request_context.workspace_config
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
             (Schema.list (Schema.non_null Graphql_keeper_records.keeper_tool_call_typ)))
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "executionIds"
                ~typ:(Arg.non_null (Arg.list (Arg.non_null Arg.string)))
            ]
        ~resolve:(fun info () keeper execution_ids ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
              ~field:"keeperToolCallsByExecutionIds"
          with
          | Error msg -> Error msg
          | Ok live -> (
              match
                Graphql_keeper_waits.read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                    Keeper_tool_call_view.read_by_execution_ids
                      ~config:live.Graphql_request_context.workspace_config ~keeper_name:keeper
                      ~execution_ids)
              with
              | Error msg -> Error msg
              | Ok (Error error) ->
                  Error
                    (Gql_field_error.Failed
                       (Keeper_tool_call_view.error_message error))
              | Ok (Ok rows) -> Ok rows))
    ; Schema.io_field "keeperFailedTurns"
        ~typ:(Schema.non_null Graphql_keeper_records.keeper_failed_turns_typ)
        ~args:
          Arg.
            [ Arg.arg "keepers"
                ~typ:(Arg.non_null (Arg.list (Arg.non_null Arg.string)))
            ]
        ~resolve:(fun info () keepers ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperFailedTurns"
          with
          | Error msg -> Error msg
          | Ok live -> Graphql_keeper_records.read_keeper_failed_turns live keepers)
    ; Schema.io_field "keeperTurnRecords"
        ~typ:(Schema.non_null Graphql_keeper_records.keeper_turn_records_typ)
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "limit" ~typ:Arg.int
            ]
        ~resolve:(fun info () keeper limit ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperTurnRecords"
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
                (Graphql_keeper_waits.read_readable_keeper ~submit:Domain_pool_ref.submit_cpu_or_inline
                   ~name:__FUNCTION__ live keeper (fun () ->
                     let store =
                       Keeper_types_support.keeper_turn_record_store
                         live.Graphql_request_context.workspace_config keeper
                     in
                     match Server_keeper_turn_records.read ~store ~limit with
                     | Error error ->
                         Error
                           (Gql_field_error.Failed
                              (Dated_jsonl.read_error_to_string error))
                     | Ok (records, skipped_rows) ->
                         Ok { Graphql_keeper_records.keeper; skipped_rows; records })))
    ; Schema.io_field "keeperCheckpoints"
        ~typ:(Schema.non_null Graphql_keeper_records.keeper_checkpoints_typ)
        ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () keeper ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperCheckpoints"
          with
          | Error msg -> Error msg
          | Ok live ->
              Result.join
                (Graphql_keeper_waits.read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                     match
                       Keeper_checkpoint_inventory.read live.Graphql_request_context.workspace_config
                         keeper
                     with
                     | Ok inventory -> Ok { Graphql_keeper_records.keeper; inventory }
                     | Error (Keeper_checkpoint_inventory.Meta_unreadable msg)
                       -> Error (Gql_field_error.Failed msg)
                     | Error Keeper_checkpoint_inventory.Keeper_not_found ->
                         Error
                           (Gql_field_error.Failed
                              (Printf.sprintf "keeper %S not found" keeper)))))
    ; Schema.io_field "keeperPromptCaptures"
        ~typ:(Schema.non_null Graphql_prompts.prompt_capture_index_typ)
        ~args:
          Arg.
            [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
            ; Arg.arg "limit" ~typ:Arg.int
            ]
        ~resolve:(fun info () keeper limit ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperPromptCaptures"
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
                (Graphql_keeper_waits.read_readable_keeper ~submit:Domain_pool_ref.submit_cpu_or_inline
                   ~name:__FUNCTION__ live keeper (fun () ->
                     match
                       Keeper_prompt_capture.list_recent
                         ~config:live.Graphql_request_context.workspace_config ~keeper ~limit
                     with
                     | Ok page -> Ok page
                     | Error error ->
                         Error
                           (Gql_field_error.Failed
                              (Keeper_prompt_capture.read_error_to_string error)))))
    ; Schema.io_field "publishedArtifactChecks"
        ~typ:(Schema.non_null Graphql_verification_evidence.artifact_checks_result_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
              ~field:"publishedArtifactChecks"
          with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.Graphql_request_context.workspace_config.base_path in
              (* Listing reads every check record file, so it runs on the
                 I/O pool. *)
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     match Published_artifact_check_store.list ~base_path with
                     | Ok listing -> Graphql_verification_evidence.artifact_checks_as_listing listing
                     | Error error ->
                         Graphql_verification_evidence.artifact_checks_as_unavailable
                           (Published_artifact_check_store.error_message error))))
    ; Schema.io_field "runtimeConfigRaw"
        ~typ:(Schema.non_null Graphql_runtime_config.runtime_config_raw_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"runtimeConfigRaw"
          with
          | Error msg -> Error msg
          | Ok _live ->
              (* Resolves the runtime.toml path and reads the file. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                (fun () -> Runtime_config_file.load_config_observation ())
              |> Result.map_error Gql_field_error.failed)
    ; Schema.io_field "workspaceMemoryContext"
        ~typ:(Schema.non_null Graphql_workspace_memory.workspace_memory_context_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"workspaceMemoryContext"
          with
          | Error msg -> Error msg
          | Ok live -> (
              let base_path = live.Graphql_request_context.workspace_config.base_path in
              let now = Time_compat.now () in
              let state = Atomic.get Graphql_workspace_memory.workspace_memory_context_cache in
              match StringMap.find_opt base_path state.Graphql_workspace_memory.wmc_entries with
              | Some entry when Graphql_workspace_memory.is_workspace_memory_entry_live ~now entry ->
                  Graphql_request_context.record_backing_stamp live
                    (Graphql_request_context.Stamp_workspace_memory_context
                       {
                         base_path;
                         gen = state.Graphql_workspace_memory.wmc_gen;
                         entry_id = entry.Graphql_workspace_memory.wm_entry_id;
                       });
                  Ok entry.Graphql_workspace_memory.wm_value
              | Some _ | None -> (
                  (* Reads the Keeper directory and every Keeper memory store. *)
                  let view, stamp =
                    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                      (fun () ->
                        let start_gen =
                          (Atomic.get Graphql_workspace_memory.workspace_memory_context_cache).Graphql_workspace_memory.wmc_gen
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
                            let entry_id = Graphql_request_context.next_backing_entry_id () in
                            let sweep_now = Time_compat.now () in
                            let committed =
                              Graphql_workspace_memory.atomic_update_workspace_memory_cache_committed
                                Graphql_workspace_memory.workspace_memory_context_cache (fun cur ->
                                  if cur.Graphql_workspace_memory.wmc_gen <> start_gen then None
                                  else
                                    match
                                      StringMap.find_opt base_path
                                        cur.Graphql_workspace_memory.wmc_entries
                                    with
                                    | Some existing
                                      when Graphql_workspace_memory.is_workspace_memory_entry_live
                                             ~now:sweep_now existing
                                           && existing.Graphql_workspace_memory.wm_cached_at
                                              > read_started_at ->
                                        None
                                    | Some _ | None ->
                                        Some
                                          {
                                            Graphql_workspace_memory.wmc_gen = cur.Graphql_workspace_memory.wmc_gen;
                                            wmc_entries =
                                              Graphql_workspace_memory.insert_bounded_workspace_memory_cache
                                                ~now:sweep_now base_path
                                                {
                                                  Graphql_workspace_memory.wm_cached_at = read_started_at;
                                                  wm_entry_id = entry_id;
                                                  wm_value = view;
                                                }
                                                cur.Graphql_workspace_memory.wmc_entries;
                                          })
                            in
                            if committed then
                              Some
                                (Graphql_request_context.Stamp_workspace_memory_context
                                   { base_path; gen = start_gen; entry_id })
                            else None)
                          else None
                        in
                        (view, stamp))
                  in
                  (match stamp with
                   | Some s -> Graphql_request_context.record_backing_stamp live s
                   | None -> Graphql_request_context.taint_response_cache live);
                  Ok view)))
    ; Schema.io_field "keeperMetrics"
        ~typ:(Schema.non_null Graphql_keeper_records.keeper_metrics_typ)
        ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
        ~resolve:(fun info () keeper ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperMetrics"
          with
          | Error msg -> Error msg
          | Ok live ->
              Result.join
                (Graphql_keeper_waits.read_readable_keeper ~name:__FUNCTION__ live keeper (fun () ->
                     match
                       Keeper_metrics_window.read live.Graphql_request_context.workspace_config
                         ~keeper_name:keeper
                     with
                     | Ok metrics -> Ok { Graphql_keeper_records.keeper; metrics }
                     | Error (Keeper_metrics_window.Store_unavailable detail) ->
                         Error (Gql_field_error.Failed detail)
                     | Error Keeper_metrics_window.Projection_disagrees ->
                         Error
                           (Gql_field_error.Failed
                              "metrics projection row count disagrees with the \
                               read window"))))
    ; Schema.io_field "taskLoop"
        ~typ:(Schema.non_null Graphql_task_loop.task_loop_result_typ)
        ~args:
          Arg.[ Arg.arg "window" ~typ:(Arg.non_null Graphql_task_loop.task_loop_window_arg_typ) ]
        ~resolve:(fun info () window ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"taskLoop" with
          | Error msg -> Error msg
          | Ok live ->
              Ok
                (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                   (fun () ->
                     Graphql_task_loop.load_task_loop_result live.Graphql_request_context.workspace_config window)))
    ; Schema.io_field "setupInventory"
        ~typ:(Schema.non_null Graphql_integrations.setup_inventory_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"setupInventory" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.Graphql_request_context.workspace_config.base_path in
              (* Reads runtime.toml and the clients' login files. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  match Server_runtime_setup_actions.config ~base_path with
                  | Error error ->
                      Error
                        (Gql_field_error.Failed
                           (Server_runtime_setup_actions.error_message error))
                  | Ok config -> Ok (Graphql_integrations.setup_inventory_of_config config)))
    ; Schema.io_field "harnessHealth"
        ~typ:(Schema.non_null Graphql_harness_health.harness_health_snapshot_typ)
        ~args:
          Arg.
            [ Arg.arg "since" ~typ:Arg.string
            ; Arg.arg "until" ~typ:Arg.string
            ]
        ~resolve:(fun info () since until ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"harnessHealth"
          with
          | Error msg -> Error msg
          | Ok live -> (
              match Graphql_harness_health.validate_harness_health_window ~since ~until with
              | Error msg ->
                  Graphql_request_context.taint_response_cache live;
                  Error (Gql_field_error.Failed msg)
              | Ok (since, until) -> (
                  let base_path = live.Graphql_request_context.workspace_config.base_path in
                  let key : Graphql_harness_health.Harness_health_cache_key.t =
                    { Graphql_harness_health.Harness_health_cache_key.base_path; since; until }
                  in
                  let now = Time_compat.now () in
                  let state = Atomic.get Graphql_harness_health.harness_health_cache in
                  match Graphql_harness_health.HarnessHealthCacheMap.find_opt key state.Graphql_harness_health.hhc_entries with
                  | Some entry when Graphql_harness_health.is_harness_health_entry_live ~now entry ->
                      Graphql_request_context.record_backing_stamp live
                        (Graphql_request_context.Stamp_harness_health
                           {
                             base_path;
                             since;
                             until;
                             gen = state.Graphql_harness_health.hhc_gen;
                             entry_id = entry.Graphql_harness_health.hh_entry_id;
                           });
                      Ok entry.Graphql_harness_health.hh_snapshot
                  | Some _ | None ->
                      let snapshot, stamp =
                        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                          (fun () ->
                            let start_gen =
                              (Atomic.get Graphql_harness_health.harness_health_cache).Graphql_harness_health.hhc_gen
                            in
                            let read_started_at = Time_compat.now () in
                            let snapshot =
                              Graphql_harness_health.load_harness_health_snapshot ?since ?until
                                ~base_path ()
                            in
                            let entry_id = Graphql_request_context.next_backing_entry_id () in
                            let sweep_now = Time_compat.now () in
                            let committed =
                              Graphql_harness_health.atomic_update_harness_health_cache_committed
                                (fun cur ->
                                  if cur.Graphql_harness_health.hhc_gen <> start_gen then None
                                  else
                                    match
                                      Graphql_harness_health.HarnessHealthCacheMap.find_opt key
                                        cur.Graphql_harness_health.hhc_entries
                                    with
                                    | Some existing
                                      when Graphql_harness_health.is_harness_health_entry_live
                                             ~now:sweep_now existing
                                           && existing.Graphql_harness_health.hh_cached_at
                                              > read_started_at ->
                                        None
                                    | Some _ | None ->
                                        Some
                                          {
                                            Graphql_harness_health.hhc_gen = cur.Graphql_harness_health.hhc_gen;
                                            hhc_entries =
                                              Graphql_harness_health.insert_bounded_harness_health_cache
                                                ~now:sweep_now key
                                                {
                                                  Graphql_harness_health.hh_cached_at = read_started_at;
                                                  hh_entry_id = entry_id;
                                                  hh_snapshot = snapshot;
                                                }
                                                cur.Graphql_harness_health.hhc_entries;
                                          })
                            in
                            let stamp =
                              if committed then
                                Some
                                  (Graphql_request_context.Stamp_harness_health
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
                       | Some s -> Graphql_request_context.record_backing_stamp live s
                       | None -> Graphql_request_context.taint_response_cache live);
                      Ok snapshot)))
    ; Schema.io_field "gateToolEvents"
        ~typ:(Schema.non_null Graphql_tool_approvals.gate_tool_events_typ)
        ~args:Arg.[ Arg.arg "windowMinutes" ~typ:Arg.int ]
        ~resolve:(fun info () window_minutes ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"gateToolEvents"
          with
          | Error msg -> Error msg
          | Ok live ->
              (* The rejection ring and the approval queue are both held in
                 memory: no file is read here, so this stays off the I/O
                 pool. *)
              Ok
                (Keeper_gate_tool_events.read
                   ~base_path:live.Graphql_request_context.workspace_config.base_path
                   ~window_minutes:
                     (Graphql_tool_approvals.gate_tool_events_window_minutes window_minutes)
                   ()))
    ; Schema.io_field "tuiPreferences"
        ~typ:(Schema.non_null Graphql_runtime_config.tui_preferences_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"tuiPreferences" with
          | Error msg -> Error msg
          | Ok live ->
              let base_path = live.Graphql_request_context.workspace_config.base_path in
              (* Reads runtime.toml. *)
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Ok
                    (Tui_preference.read_settings
                       ~path:
                         (Config_dir_resolver.runtime_toml_path_for_base_path
                            ~base_path))))
    ; Schema.io_field "toolQuality"
        ~typ:(Schema.non_null Graphql_tool_quality.tool_quality_typ)
        ~args:
          Arg.
            [ Arg.arg "n" ~typ:Arg.int
            ; Arg.arg "windowHours" ~typ:Arg.float
            ]
        ~resolve:(fun info () n window_hours ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"toolQuality"
          with
          | Error msg -> Error msg
          | Ok _live ->
              Graphql_tool_quality.read_tool_quality
                (Tool_quality.bounded_sampling ?n ?window_hours ()))
    ; Schema.io_field "keeperEfficiency"
        ~typ:(Schema.non_null Graphql_keeper_costs.keeper_efficiency_month_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperEfficiency"
          with
          | Error msg -> Error msg
          | Ok live ->
              let masc_root = Workspace.masc_dir live.Graphql_request_context.workspace_config in
              let month =
                Keeper_efficiency.month_of_unix_time (Unix.time ())
              in
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Graphql_keeper_costs.ledger_read_result (fun () ->
                      Keeper_efficiency.read_month ~masc_root ~month)))
    ; Schema.io_field "keeperCosts"
        ~typ:(Schema.non_null Graphql_keeper_costs.keeper_cost_window_typ)
        ~args:Arg.[ Arg.arg "windowMinutes" ~typ:(Arg.non_null Arg.int) ]
        ~resolve:(fun info () window_minutes ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperCosts"
          with
          | Error msg -> Error msg
          | Ok live ->
              (match live.Graphql_request_context.keeper_costs with
               | None ->
                   Error
                     (Gql_field_error.Failed
                        "Keeper costs reader is not configured")
               | Some read ->
                   read ~window_minutes |> Result.map_error Gql_field_error.failed))
    ; Schema.io_field "keeperGatewaySpend"
        ~typ:(Schema.non_null Graphql_keeper_costs.keeper_gateway_spend_window_typ)
        ~args:Arg.[ Arg.arg "days" ~typ:(Arg.non_null Arg.int) ]
        ~resolve:(fun info () days ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"keeperGatewaySpend"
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
                let masc_root = Workspace.masc_dir live.Graphql_request_context.workspace_config in
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () ->
                    Graphql_keeper_costs.ledger_read_result (fun () ->
                        Keeper_efficiency.read_gateway_spend_window ~masc_root
                          ~now:(Unix.time ()) ~days)))
    ; Schema.io_field "runtimeProbe"
        ~typ:(Schema.non_null Graphql_runtime_metrics.runtime_probe_typ)
        ~args:Arg.[ Arg.arg "force" ~typ:Arg.bool ]
        ~resolve:(fun info () force ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"runtimeProbe"
          with
          | Error msg -> Error msg
          | Ok live ->
              (match live.Graphql_request_context.runtime_probe with
               | None ->
                   Error
                     (Gql_field_error.Failed
                        "Runtime probe reader is not configured")
               | Some read ->
                   Ok (read ~force:(Option.value force ~default:false))))
    ; Schema.io_field "toolSeries"
        ~typ:(Schema.non_null Graphql_mounted_fields.tool_series_types.series)
        ~args:
          Arg.
            [ Arg.arg "bucket" ~typ:(Arg.non_null Graphql_tool_series.width_arg)
            ; Arg.arg "sinceHours" ~typ:Arg.int
            ; Arg.arg "utcOffsetMin" ~typ:Arg.int
            ; Arg.arg "toolName" ~typ:Arg.string
            ]
        ~resolve:(fun info () width since_hours utc_offset_min tool_name ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"toolSeries"
          with
          | Error msg -> Error msg
          | Ok live ->
              (match live.Graphql_request_context.tool_series with
               | None ->
                   Error
                     (Gql_field_error.Failed
                        "Tool series reader is not configured")
               | Some read ->
                   read
                     ~since_hours:
                       (Float.of_int
                          (Option.value since_hours
                             ~default:Tool_metrics_series.default_since_hours))
                     ~width ?utc_offset_min ?tool_name ()
                   |> Result.map_error Gql_field_error.failed))
    ; Graphql_mounted_fields.models_metrics_query_field
    ; tasks_query_field
    ; Schema.io_field "repositoryPulls"
        ~typ:(Schema.non_null Graphql_repositories.repository_pulls_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match
            Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"repositoryPulls"
          with
          | Error msg -> Error msg
          | Ok _live -> Ok (Repository_pulls.current ()))
    ]
    @ Graphql_mounted_fields.wiki_bundle.query_fields
    @ [
      Graphql_mounted_fields.world_memory_and_skills_fields.world_memory_field
    ; Graphql_mounted_fields.board_post_memories_field
    ]
    @ Graphql_mounted_fields.patchbay_query_fields
    @ [ Graphql_mounted_fields.keeper_identity_connections_field
      ; Graphql_mounted_fields.keeper_addon_subscriptions_field
      ; Graphql_mounted_fields.dashboard_shell_field
      ; Graphql_mounted_fields.host_disk_field
      ; Graphql_mounted_fields.keeper_cleanup_field
      ; Graphql_mounted_fields.shared_storage_field
      ]
    @ Graphql_mounted_fields.storage_candidate_fields
    @ Graphql_mounted_fields.board_bundle.query_fields
    @ Graphql_mounted_fields.gate_bundle.query_fields
    @ Graphql_mounted_fields.published_artifacts_bundle.query_fields
    @ Graphql_mounted_fields.dashboard_gate_fields
    @ Graphql_mounted_fields.sandboxes_query_fields
    @ Graphql_mounted_fields.keepers_query_fields
    @ Graphql_mounted_fields.candle_query_fields
    @ Graphql_mounted_fields.runtime_tools_usage_query_fields
    @ Graphql_mounted_fields.logs_and_keeper_memory_query_fields
    @ Graphql_mounted_fields.ops_core_query_fields
    @ Graphql_mounted_fields.lane_addons_bundle.query_fields
    @ Graphql_mounted_fields.merged_activity_query_fields
    @ Graphql_mounted_fields.connector_turns_bundle.query_fields
    @ Graphql_mounted_fields.web_push_query_fields)

(* ------------------------------------------------------------------------- *)
(* Introspection-driven schema index, SDL printer, and upfront validator     *)
(* ------------------------------------------------------------------------- *)

(* Eagerly built at module initialization (zero disk I/O) so OCaml 5 domains
   never race on Stdlib.Lazy.force. *)
let schema_meta : Graphql_schema_meta.t =
  match Graphql_parser.parse Graphql_schema_meta.introspection_query with
  | Error err -> invalid_arg ("internal introspection parse failed: " ^ err)
  | Ok doc ->
      (match Schema.execute (Graphql_execution.full_schema execution) Graphql_request_context.Introspection_only doc with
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
      Graphql_field_permissions.field_permissions
  with
  | Some (_, _, Graphql_field_permissions.Holds perm) -> perm = Masc_domain.CanReadState
  | Some (_, _, (Graphql_field_permissions.Any_caller | Graphql_field_permissions.Owns_provider | Graphql_field_permissions.Owns_keeper)) | None -> false

let prepare_operation ~cacheable doc op =
  let frag_map = Graphql_response_cache.collect_doc_fragments doc in
  let cacheable_field (f : Graphql_parser.field) =
    cacheable &&
    match f.name with
    | "workspaceMemoryLedger" | "workspaceMemoryContext" | "harnessHealth" ->
        is_can_read_state_query_field f.name
    | "planning" ->
        is_can_read_state_query_field f.name
        && Graphql_response_cache.is_pure_planning_selection_set ~frag_map ~visiting:StringSet.empty f.selection_set
    | _ -> false
  in
  Graphql_execution.prepare execution ~cacheable:cacheable_field
    ~find_fragment:(fun name -> StringMap.find_opt name frag_map) op

type validated_document = {
  document : Graphql_parser.document;
  operation : Graphql_parser.operation;
  plan : Graphql_request_context.ctx Graphql_execution.plan;
  source : string;
      (* The document text. A cached document keeps the cache key's copy,
         so requests with the same text share one string. *)
}

type validated_doc_entry = { vdc_seq : int; validated : validated_document }

type validated_doc_cache_state = {
  vdc_next_seq : int;
  vdc_entries : validated_doc_entry ValidatedDocCacheMap.t;
}

let validated_doc_cache : validated_doc_cache_state Atomic.t =
  Atomic.make { vdc_next_seq = 0; vdc_entries = ValidatedDocCacheMap.empty }

let rec cache_validated_doc (key : Validated_doc_cache_key.t) validated =
  let cur = Atomic.get validated_doc_cache in
  if ValidatedDocCacheMap.mem key cur.vdc_entries then ()
  else
    let seq = cur.vdc_next_seq in
    let with_entry =
      ValidatedDocCacheMap.add key
        { vdc_seq = seq; validated }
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
      cache_validated_doc key validated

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
      Ok entry.validated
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
              let plan = prepare_operation ~cacheable doc op in
              let validated = { document = doc; operation = op; plan; source = query } in
              if cacheable then cache_validated_doc key validated;
              Ok validated))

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

(* RFC the-registry-knows-who-reads-each-field §3.5 「받기」: a request names
   its document by text or by id, never both. An id is only the key the text
   is found by; the text then goes through what a [query] goes through. *)
type request_document = Query_text of string | Document_id of string

let request_document ~query ~document_id =
  match (query, document_id) with
  | None, None -> None
  | Some text, None -> Some (Ok (Query_text text))
  | None, Some id -> Some (Ok (Document_id id))
  | Some _, Some _ ->
      Some
        (Error
           (error_http_response `Bad_request
              "Send either query or documentId, not both"))

let document_error_code = function
  | Dashboard_graphql_documents.Unknown _ -> "UNKNOWN_DOCUMENT"
  | Dashboard_graphql_documents.Unavailable _ -> "DOCUMENTS_UNAVAILABLE"

let document_error_response error : http_response =
  {
    http_status = `Bad_request;
    http_payload =
      Response_json
        (`Assoc
           [
             ( "errors",
               `List
                 [
                   `Assoc
                     [
                       ( "message",
                         `String
                           (Dashboard_graphql_documents.lookup_error_to_string
                              error) );
                       ( "extensions",
                         `Assoc [ ("code", `String (document_error_code error)) ]
                       );
                     ];
                 ] );
           ]);
    has_data = false;
    has_errors = true;
  }

let document_query ~find_document = function
  | Query_text text -> Ok text
  | Document_id id -> Result.map_error document_error_response (find_document id)

let document_id_of = function Query_text _ -> None | Document_id id -> Some id

(* RFC the-registry-knows-who-reads-each-field §3.4: layer 3 usage. The
   server installs a sink only when layer 3 is on; without one a request does
   no usage work. A request only hands over what it already holds; the
   sending fiber parses the text and counts coordinates later through
   [usage_record]. The parsed document stays out: a long one is not in the
   validation cache, and its AST takes many times the bytes of its text, so
   the buffer's byte bound would not hold. *)
type usage_observation = {
  usage_query : string;
  usage_operation_name : string option;
  usage_variables : Graphql_hive_coordinates.variables;
  usage_timestamp_ms : int;
  usage_duration_ns : int;
  usage_errors_total : int;
  usage_client : Graphql_hive_usage_report.client option;
  usage_document_id : string option;
}

let usage_query observation = observation.usage_query

let usage_weight observation =
  List.fold_left
    (fun sum text -> sum + String.length text)
    0
    (observation.usage_query
     :: (Option.to_list observation.usage_operation_name
        @ Option.to_list observation.usage_document_id
        @ Graphql_hive_coordinates.set_names observation.usage_variables))
  + Option.fold ~none:0 ~some:Graphql_hive_usage_report.client_bytes observation.usage_client

(* The client bound comes with the sink: both are layer 3's settings, and a
   request reads a client only while a sink takes it. *)
type usage_sink = { add : usage_observation -> unit; client_max_bytes : int }

let usage_sink : usage_sink option Atomic.t = Atomic.make None

let install_usage_sink ~client_max_bytes add =
  Atomic.set usage_sink (Some { add; client_max_bytes })

let remove_usage_sink () = Atomic.set usage_sink None

let usage_client_of_headers header =
  match Atomic.get usage_sink with
  | None -> None
  | Some { client_max_bytes; add = _ } ->
      Graphql_hive_usage_report.client_of_headers ~max_bytes:client_max_bytes header

(* The entry cache takes the document validation cache's bounds, as the RFC
   fixes them. A problem is logged when it is computed, not on each hit. *)
let usage_entries () =
  Graphql_hive_usage_entries.create
    ~max_entries:validated_doc_cache_max_entries
    ~max_query_bytes:validated_doc_cache_max_query_bytes
    ~parse:parse_query_safe
    ~on_problem:(fun problem ->
      Log.Server.warn "graphql_hive: usage not recorded: %s"
        (Graphql_hive_usage_entries.problem_to_string problem))
    (Graphql_schema_meta.coordinate_schema schema_meta)

let usage_record entries observation =
  match
    Graphql_hive_usage_entries.entry entries ~query:observation.usage_query
      ~operation_name:observation.usage_operation_name
      ~variables:observation.usage_variables
  with
  | Ok entry ->
      Some
        (Graphql_hive_usage_report.record entry
           ~timestamp_ms:observation.usage_timestamp_ms
           ~duration_ns:observation.usage_duration_ns
           ~errors_total:observation.usage_errors_total ~client:observation.usage_client
           ~document_id:observation.usage_document_id)
  | Error
      ( Graphql_hive_usage_entries.Unparsable _
      | Graphql_hive_usage_entries.Collect_failed _
      | Graphql_hive_usage_entries.No_coordinates ) ->
      None

(* [has_errors] decides; the count comes from the body when it has a list. *)
let response_errors_total (response : http_response) =
  if not response.has_errors then 0
  else
    match response.http_payload with
    | Response_json (`Assoc fields) -> (
        match List.assoc_opt "errors" fields with
        | Some (`List (_ :: _ as errors)) -> List.length errors
        | Some (`List [] | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Null | `String _)
        | None ->
            1)
    | Response_json (`Bool _ | `Float _ | `Int _ | `List _ | `Null | `String _)
    | Response_preencoded _ | Response_error_body _ ->
        1

let ms_per_second = 1000.

let observe_usage ~started ~client ~document_id ~query ~operation_name ~raw_vars response =
  match Atomic.get usage_sink with
  | None -> ()
  | Some { add; client_max_bytes = _ } ->
      add
        {
          usage_query = query;
          usage_operation_name = operation_name;
          usage_variables = Graphql_hive_coordinates.variables raw_vars;
          usage_timestamp_ms = Float.to_int (Time_compat.now () *. ms_per_second);
          usage_duration_ns = Int64.to_int (Mtime.Span.to_uint64_ns (Mtime_clock.count started));
          usage_errors_total = response_errors_total response;
          usage_client = client;
          usage_document_id = document_id;
        }

let handle_query_http ~config ~caller ?keeper_costs ?runtime_probe
    ?tool_series ?models_metrics ?reads_keeper ?keeper_turn_census
    ?board_reader ?reads_attachment ?authz_state ?observer_instance_id ?usage_client ?document_id ?(allow_mutations = true) ?variables_json ?operation_name ~query () :
    http_response =
  let started = Mtime_clock.counter () in
  let operation_name = normalize_operation_name operation_name in
  match parse_raw_variables variables_json with
  | Error msg -> error_http_response `Bad_request msg
  | Ok raw_vars ->
      (match parse_and_validate_cached ~allow_mutations ?operation_name query with
       | Error err -> error_http_response `Bad_request err
       | Ok { document = doc; operation = op; plan; source } ->
           (* Counted: every request past parsing and validation, whatever
              body follows (RFC §3.4 "세는 것"). *)
           let response =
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
                  let cacheable_root_fields = Graphql_execution.response_cache_fields plan in
                  match cacheable_root_fields with
                  | [] -> None
                  | _ :: _ ->
                      let authorized_all =
                        List.for_all
                          (fun field ->
                            match
                              Graphql_field_permissions.authorize_caller_entry caller ~parent:"Query"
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
                              Graphql_response_cache.Response_cache_key.rc_base_path =
                                config.Workspace_utils.base_path;
                              rc_query = query;
                              rc_operation_name = operation_name;
                              rc_variables_key;
                            })
                          (Graphql_response_cache.canonical_variables_key variables)
                in
                let cached_hit =
                  match response_cache_key with
                  | None -> None
                  | Some key ->
                      Graphql_response_cache.lookup_response_cache_entry ~now:(Time_compat.now ()) key
                in
                (match cached_hit with
                 | Some preencoded ->
                     Atomic.incr Graphql_response_cache.response_cache_hits;
                     {
                       http_status = `OK;
                       http_payload = Response_preencoded preencoded;
                       has_data = true;
                       has_errors = false;
                     }
                 | None ->
                     let ctx =
                       Graphql_request_context.make_live_ctx ~config ~caller
                         ?keeper_costs ?runtime_probe ?tool_series
                         ?models_metrics ?reads_keeper ?keeper_turn_census ?board_reader
                         ?reads_attachment ?authz_state ?observer_instance_id ()
                     in
                     let execute document =
                       let schema = Graphql_execution.schema_for_execution plan in
                       match variables with
                       | [] -> Schema.execute schema ctx ?operation_name document
                       | vars ->
                           Schema.execute schema ctx ~variables:vars
                             ?operation_name document
                     in
                     let result =
                       if Graphql_execution.runs_on_pool plan then (
                         Option.iter
                           (fun reads ->
                             match execute reads with
                             | Ok (`Response _ | `Stream _) | Error _ -> ())
                           (Graphql_execution.read_first plan);
                         Domain_pool_ref.submit_io_or_inline
                           ~name:"Graphql_api.execute" (fun () -> execute doc))
                       else execute doc
                     in
                     (match result with
                      | Ok (`Response json) ->
                          let has_data, has_errors = inspect_graphql_json json in
                          let http_payload =
                            match (response_cache_key, ctx) with
                            | Some key, Graphql_request_context.Live live
                              when has_data
                                   && not has_errors
                                   && not !(live.Graphql_request_context.response_cache_taint) -> (
                                match !(live.Graphql_request_context.response_cache_stamps) with
                                | [] -> Response_json json
                                | stamps ->
                                    let preencoded =
                                      Graphql_response_cache.preencode_json_response json
                                    in
                                    Graphql_response_cache.store_response_cache_entry
                                      ~now:(Time_compat.now ()) key ~stamps
                                      ~preencoded;
                                    Response_preencoded preencoded)
                            | (None | Some _), (Graphql_request_context.Live _ | Graphql_request_context.Introspection_only) ->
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
                          })))
           in
           observe_usage ~started ~client:usage_client ~document_id ~query:source ~operation_name ~raw_vars response;
           response)

let response_of_http (r : http_response) : response =
  let body =
    match r.http_payload with
    | Response_error_body s -> s
    | Response_json json -> Yojson.Basic.to_string json
    | Response_preencoded p -> p.Graphql_response_cache.body
  in
  { status = r.http_status; body }

let handle_query ~config ~caller ?keeper_costs ?runtime_probe
    ?tool_series ?models_metrics ?reads_keeper ?keeper_turn_census
    ?board_reader ?reads_attachment ?authz_state ?observer_instance_id ?allow_mutations ?variables_json ?operation_name ~query () :
    response =
  handle_query_http ~config ~caller ?keeper_costs ?runtime_probe
    ?tool_series ?models_metrics ?reads_keeper ?keeper_turn_census
    ?board_reader ?reads_attachment ?authz_state ?observer_instance_id ?allow_mutations ?variables_json ?operation_name ~query ()
  |> response_of_http

let string_member fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _) ->
      Error (Printf.sprintf "Field %S must be a string" name)

let handle_request_http ~config ~caller ?keeper_costs
    ?runtime_probe ?tool_series ?models_metrics ?reads_keeper ?keeper_turn_census
    ?board_reader ?reads_attachment ?authz_state ?observer_instance_id ?usage_client
    ~find_document body_str : http_response =
  match Safe_ops.parse_json_safe ~context:"graphql" body_str with
  | Error msg -> error_http_response `Bad_request msg
  | Ok (`Assoc fields) ->
      (match (string_member fields "query", string_member fields "documentId") with
       | Error msg, (Ok _ | Error _) | Ok _, Error msg ->
           error_http_response `Bad_request msg
       | Ok query, Ok document_id ->
       match request_document ~query ~document_id with
       | None ->
           error_http_response `Bad_request "Missing query or documentId field"
       | Some (Error response) -> response
       | Some (Ok document) ->
       match document_query ~find_document document with
       | Error response -> response
       | Ok query ->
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
                handle_query_http ~config ~caller ?keeper_costs
                  ?runtime_probe ?tool_series ?models_metrics ?reads_keeper ?keeper_turn_census ?board_reader ?reads_attachment ?authz_state ?observer_instance_id ?usage_client ?document_id:(document_id_of document) ~allow_mutations:true ?variables_json ?operation_name ~query
                  ()))
  | Ok _ ->
      error_http_response `Bad_request "Request body must be a JSON object"

let handle_request ~config ~caller ?keeper_costs
    ?runtime_probe ?tool_series ?models_metrics ?reads_keeper ?keeper_turn_census
    ?board_reader ?reads_attachment ?authz_state ?observer_instance_id ~find_document body_str :
    response =
  handle_request_http ~config ~caller ?keeper_costs
    ?runtime_probe ?tool_series ?models_metrics ?reads_keeper ?keeper_turn_census
    ?board_reader ?reads_attachment ?authz_state ?observer_instance_id ~find_document body_str
  |> response_of_http
