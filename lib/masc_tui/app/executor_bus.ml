open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

type bus_key =
  | Key_get of Epoch.t * string
  | Key_read of Epoch.t * string * Clock.Mono.t
  | Key_freshness of Epoch.t * Subscriptions.stream_id
  | Key_machine of Epoch.t * Wire_machine_stream.subscription
  | Key_memory_diagram of Epoch.t * int

let equal_bus_key a b =
  match a, b with
  | Key_get (ex, x), Key_get (ey, y) -> Epoch.equal ex ey && String.equal x y
  | Key_freshness (ex, x), Key_freshness (ey, y) ->
      Epoch.equal ex ey && Subscriptions.equal_stream_kind x y
  | Key_read (ex, x, tx), Key_read (ey, y, ty) ->
      Epoch.equal ex ey && String.equal x y && Clock.Mono.equal tx ty
  | Key_machine (ex, x), Key_machine (ey, y) ->
      Epoch.equal ex ey && Wire_machine_stream.equal_subscription x y
  | Key_memory_diagram (ex, x), Key_memory_diagram (ey, y) ->
      Epoch.equal ex ey && Int.equal x y
  | Key_get _, (Key_freshness _ | Key_read _ | Key_machine _ | Key_memory_diagram _)
  | Key_freshness _, (Key_get _ | Key_read _ | Key_machine _ | Key_memory_diagram _)
  | Key_read _, (Key_get _ | Key_freshness _ | Key_machine _ | Key_memory_diagram _)
  | Key_machine _, (Key_get _ | Key_freshness _ | Key_read _ | Key_memory_diagram _)
  | Key_memory_diagram _, (Key_get _ | Key_freshness _ | Key_read _ | Key_machine _) ->
      false

let stream_kind_tag = function
  | Subscriptions.Stream_observer -> 0
  | Subscriptions.Stream_fleet -> 1
  | Subscriptions.Stream_model_metrics -> 2
  | Subscriptions.Stream_tool_metrics_series -> 3
  | Subscriptions.Stream_logs _ -> 4
  | Subscriptions.Stream_machine _ -> 5

let hash_bus_key = function
  | Key_get (epoch, path) -> Hashtbl.hash (0, Epoch.to_int epoch, path)
  | Key_read (epoch, path, stamp) ->
      Hashtbl.hash (2, Epoch.to_int epoch, path, Clock.Mono.to_ns stamp)
  | Key_freshness (epoch, stream) ->
      Hashtbl.hash (1, Epoch.to_int epoch, stream_kind_tag stream)
  | Key_machine (epoch, subscription) ->
      Hashtbl.hash (3, Epoch.to_int epoch, subscription.id)
  | Key_memory_diagram (epoch, request_id) ->
      Hashtbl.hash (4, Epoch.to_int epoch, request_id)

type bus = (bus_key, Msg.t, Msg.t) Ui_bus.t

let create_bus ?stream_capacity ?on_wake () =
  Ui_bus.create ?stream_capacity ~key_equal:equal_bus_key
    ~key_hash:hash_bus_key ?on_wake ()

let get_request_keys ~epoch ~path ~requested_at (req : Cmd.get_request) =
  let base = Printf.sprintf "%d:%s" (Epoch.to_int epoch) path in
  (* One URL can feed distinct reducers. Preserve that identity both while
     the HTTP request is running and while its reply awaits the UI drain. *)
  let scoped suffix =
    Some (base ^ suffix), Key_get (epoch, path ^ suffix)
  in
  match req with
  (* A reopened inspector can ask about the same worker before the first
     answer arrives. Only the later read's timestamp can fill its slot. *)
  | Cmd.Get_chat_queue _ | Cmd.Get_chat_status _
  | Cmd.Get_addon_impact _ | Cmd.Get_addon_logs _ ->
      None, Key_read (epoch, path, requested_at)
  | Cmd.Get_model_settings generation -> scoped (Printf.sprintf "#model-settings=%d" generation)
  | Cmd.Get_model_key_settings { attempt; _ } ->
      (* The check must observe a read issued after this particular save. *)
      scoped (Printf.sprintf "#key-check=%d" attempt)
  | Cmd.Get_tui_preferences generation ->
      scoped (Printf.sprintf "#preferences=%d" generation)
  | Cmd.Get_auth_provider_accounts generation | Cmd.Get_auth_integrations generation ->
      scoped (Printf.sprintf "#account-read=%d" generation)
  (* Status responses own individual forms. A passive refresh must not
     swallow a foreground lookup of the same worker and request. *)
  | Cmd.Get_lane_addon_action_status { submission_id; _ } ->
      scoped (Printf.sprintf "#addon-action=%d" submission_id)
  | Cmd.Get_connectors generation ->
      scoped (Printf.sprintf "#connectors=%d" generation)
  | Cmd.Get_shop_receipts { generation; _ } -> scoped (Printf.sprintf "#receipts=%d" generation)
  | Cmd.Get_study request -> scoped (Printf.sprintf "#study=%d" request.generation)
  | Cmd.Get_memory_scene request | Cmd.Get_memory_scene_image (request, _) ->
      scoped (Printf.sprintf "#scene=%d" request.generation)
  (* A reopened view of the same machine must not join the old view's read. *)
  | Cmd.Get_machine_screen { id; _ } -> scoped (Printf.sprintf "#machine-screen=%d" id)
  | Cmd.Get_keeper_prompt_captures { generation; _ }
  | Cmd.Get_keeper_prompt_capture { generation; _ }
  | Cmd.Get_keeper_prompt_diff { generation; _ } ->
      scoped (Printf.sprintf "#prompt=%d" generation)
  | Cmd.Get_keeper_turn_flow { generation; _ } -> scoped (Printf.sprintf "#turn-flow=%d" generation)
  | Cmd.Get_causal_waterfall { generation; _ } ->
      scoped (Printf.sprintf "#causal-waterfall=%d" generation)
  | Cmd.Get_keeper_items { generation; _ } -> scoped (Printf.sprintf "#wardrobe=%d" generation)
  (* A re-read must not join the read of an earlier view. *)
  | Cmd.Get_keeper_personal_memory { generation; _ } ->
      scoped (Printf.sprintf "#personal=%d" generation)
  | Cmd.Get_keeper_git_checkouts { generation; _ } ->
      scoped (Printf.sprintf "#git-checkouts=%d" generation)
  | Cmd.Get_keeper_git_changes { generation; _ } ->
      scoped (Printf.sprintf "#git-changes=%d" generation)
  | Cmd.Get_keeper_row { observer_instance_id; _ } ->
      scoped ("#owner=" ^ Wire_common.percent_encode observer_instance_id)
  | Cmd.Get_sandboxes | Cmd.Get_keeper_sandbox _ -> scoped ""
  | Cmd.Get_keeper_turn_records _ -> scoped "#fleet-turns"
  | Cmd.Get_keeper_context_turn_records _ -> scoped "#context-turns"
  | Cmd.Get_keeper_tool_calls { turn_ref = Some tr; _ } -> scoped ("#turn_ref=" ^ tr)
  | Cmd.Get_keeper_tool_calls { turn_ref = None; _ } -> scoped "#tool-calls"
  | Cmd.Get_keeper_operator_note { modal_prefill_id = Some id; _ } ->
      scoped (Printf.sprintf "#note-prefill=%d" id)
  | Cmd.Get_keeper_operator_note { modal_prefill_id = None; _ } ->
      (* A post-save readback must be able to complete ahead of an older
         passive Context read in the same Keeper and epoch. *)
      None, Key_read (epoch, path, requested_at)
  | Cmd.Get_schedule_page { generation; _ }
  | Cmd.Get_schedule_history { generation; _ } ->
      scoped (Printf.sprintf "#schedule-%d" generation)
  (* A decision's readback must not join a read that predates the write. *)
  | Cmd.Get_asks generation | Cmd.Get_tool_approvals generation ->
      scoped (Printf.sprintf "#decision=%d" generation)
  | Cmd.Get_tool_series _
  | Cmd.Get_planning | Cmd.Get_verifications _
  | Cmd.Get_gate_pending | Cmd.Get_artifacts _
  | Cmd.Get_workspace_file _ ->
      scoped ""
  | Cmd.Get_harness_correction { submission_id; _ } ->
      scoped (Printf.sprintf "#correction=%d" submission_id)
  | Cmd.Get_harness_health ->
      let _, snapshot_key =
        scoped (Printf.sprintf "#%Ld" (Clock.Mono.to_ns requested_at))
      in
      Some base, snapshot_key
  | Cmd.Get_health
  | Cmd.Get_auth_whoami
  | Cmd.Get_auth_keepers
  | Cmd.Get_auth_keeper_conversation _
  | Cmd.Get_dashboard_shell
  | Cmd.Get_keepers_roster
  | Cmd.Get_keeper_turns
  | Cmd.Get_chat_history _
  | Cmd.Get_chat_operation_events _
  | Cmd.Get_schedules _
  | Cmd.Get_candle_ledger _
  | Cmd.Get_board_feed _
  | Cmd.Get_board_hearths
  | Cmd.Get_board_thread _
  | Cmd.Get_wiki_index
  | Cmd.Get_wiki_page _
  | Cmd.Get_wiki_log _
  | Cmd.Get_wiki_search _
  | Cmd.Get_wiki_lint
  | Cmd.Get_artifact_detail _
  | Cmd.Get_artifact_checks
  | Cmd.Get_world_memory
  | Cmd.Get_memory_diff _
  | Cmd.Get_keeper_memory_os_internals _
  | Cmd.Get_keeper_memory_facts _
  | Cmd.Get_keeper_memory_activity _
  | Cmd.Get_keeper_memory_health _
  | Cmd.Get_keeper_provider_input _
  | Cmd.Get_keeper_provider_input_part _
  | Cmd.Get_keeper_cache_outcome _
  | Cmd.Get_keeper_next_request _
  | Cmd.Get_keeper_turn_transcript _
  | Cmd.Get_keeper_tool_stats _
  | Cmd.Get_keeper_tool_result _
  | Cmd.Get_keeper_costs _
  | Cmd.Get_efficiency
  | Cmd.Get_models_metrics _
  | Cmd.Get_runtime_metrics
  | Cmd.Get_runtime_resolved
  | Cmd.Get_reliability_scorecard
  | Cmd.Get_model_connections
  | Cmd.Get_model_login _
  | Cmd.Get_runtime_accounts
  | Cmd.Get_setup_inventory
  | Cmd.Get_setup_login_status _
  | Cmd.Get_exact_lane_runs _
  | Cmd.Get_patchbay_runs
  | Cmd.Get_tools_catalog _
  | Cmd.Get_skills
  | Cmd.Get_browser_lane
  | Cmd.Get_lane_addons
  | Cmd.Get_addon_history
  | Cmd.Get_mcp_clients
  | Cmd.Get_repositories
  | Cmd.Get_repository_detail _
  | Cmd.Get_repository_activity _
  | Cmd.Get_system_logs _
  | Cmd.Get_config_schema _
  | Cmd.Get_verification_evidence _
  | Cmd.Get_verification_summary
  | Cmd.Get_verification_rocq _
  | Cmd.Get_activity_events
  | Cmd.Get_keeper_runtime_trace _
  | Cmd.Get_keeper_metrics _
  | Cmd.Get_keeper_sandbox_logs _
  | Cmd.Get_workspace_children _
  | Cmd.Get_workspace_files _
  | Cmd.Get_workspace_search _
  | Cmd.Get_global_search _
  | Cmd.Get_git_branches _
  | Cmd.Get_git_worktrees _
  | Cmd.Get_git_status _
  | Cmd.Get_git_blame _
  | Cmd.Get_lsp_question _
  | Cmd.Get_git_log _
  | Cmd.Get_git_diff _
  | Cmd.Get_workspace_memory_ledger
  | Cmd.Get_workspace_memory_context
  | Cmd.Get_keeper_memory_journal _
  | Cmd.Get_oauth_providers
  | Cmd.Get_oauth_attached_tools _
  | Cmd.Get_oauth_attempt_status _
  | Cmd.Get_github_identity _
  | Cmd.Get_addon_package_catalog
  | Cmd.Get_addon_package_preview _
  | Cmd.Get_connector_names _
  | Cmd.Get_keeper_checkpoints _
  | Cmd.Get_tool_approval_modes
  | Cmd.Get_late_approval_attempts
  | Cmd.Get_tool_quality _
  | Cmd.Get_gate_tool_events _
  | Cmd.Get_keeper_waiting_inventory _
  | Cmd.Get_keeper_board_attention_status _
  | Cmd.Get_skill_editor_sources
  | Cmd.Get_async_requests
  | Cmd.Get_prompts
  | Cmd.Get_presets
  | Cmd.Get_preset_show _
  | Cmd.Get_exact_lane_run_detail _
  | Cmd.Get_goal_confirmation _
  | Cmd.Get_lane_addon_declaration _
  | Cmd.Get_lane_addon_slice _
  | Cmd.Get_lane_addon_asks _ ->
      scoped ""
