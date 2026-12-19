(** Tool_catalog — Visibility metadata for MCP tools.

    Central registry for tool access control:
    - Visibility: Default (public) vs Hidden (internal-only)
    - Implementation status: every registered tool is Real
    - Surface: Canonical per-surface tool name membership SSOT

    Sub-module:
    - Tool_catalog_surfaces: surface type and canonical tool lists

    @since 2.188.0 — Decomposed from monolithic tool_catalog.ml *)

(* ================================================================ *)
(* Types                                                            *)
(* ================================================================ *)

type visibility =
  | Default
  | Hidden

type metadata = {
  visibility : visibility;
  reason : string option;
  allow_direct_call_when_hidden : bool;
  readonly : bool option;
  mcp_context_required : bool option;
  idempotent : bool option;
  required_permission : Masc_domain.permission;
}

type execution_policy_axis =
  | Read_only_axis
  | Idempotent_axis
  | Mcp_context_required_axis

type execution_policy = {
  is_read_only : bool;
  is_idempotent : bool;
  mcp_context_required : bool;
}

type execution_policy_error =
  | Missing_execution_policy of
      { tool_name : string
      ; missing_axes : execution_policy_axis list
      }

let execution_policy_axis_to_string = function
  | Read_only_axis -> "readonly"
  | Idempotent_axis -> "idempotent"
  | Mcp_context_required_axis -> "mcp_context_required"
;;

let execution_policy_error_to_string = function
  | Missing_execution_policy { tool_name; missing_axes } ->
    Printf.sprintf
      "tool %s is missing required execution policy metadata: %s"
      tool_name
      (missing_axes
       |> List.map execution_policy_axis_to_string
       |> String.concat ", ")
;;

let execution_policy_of_metadata ~tool_name (metadata : metadata) =
  match
    ( metadata.readonly
    , metadata.idempotent
    , metadata.mcp_context_required )
  with
  | Some is_read_only, Some is_idempotent, Some mcp_context_required ->
    Ok { is_read_only; is_idempotent; mcp_context_required }
  | readonly, idempotent, mcp_context_required ->
    let missing_axes =
      [ Option.fold ~none:(Some Read_only_axis) ~some:(fun _ -> None) readonly
      ; Option.fold ~none:(Some Idempotent_axis) ~some:(fun _ -> None) idempotent
      ; Option.fold
          ~none:(Some Mcp_context_required_axis)
          ~some:(fun _ -> None)
          mcp_context_required
      ]
      |> List.filter_map Fun.id
    in
    Error (Missing_execution_policy { tool_name; missing_axes })
;;

(* ================================================================ *)
(* Metadata constructors                                            *)
(* ================================================================ *)

let default_metadata ~required_permission =
  {
    visibility = Default;
    reason = None;
    allow_direct_call_when_hidden = false;
    readonly = None;
    mcp_context_required = None;
    idempotent = None;
    required_permission;
  }

let hidden_active ?(allow_direct_call_when_hidden = true) ~required_permission reason =
  {
    visibility = Hidden;
    reason = Some reason;
    allow_direct_call_when_hidden;
    readonly = None;
    mcp_context_required = None;
    idempotent = None;
    required_permission;
  }

let with_semantic_flags ?readonly ?mcp_context_required ?idempotent meta =
  {
    meta with
    readonly =
      (match readonly with Some value -> Some value | None -> meta.readonly);
    mcp_context_required =
      (match mcp_context_required with
      | Some value -> Some value
      | None -> meta.mcp_context_required);
    idempotent =
      (match idempotent with Some value -> Some value | None -> meta.idempotent);
  }

let with_execution_policy
    ~readonly
    ~idempotent
    ?(mcp_context_required = false)
    meta
  =
  with_semantic_flags
    ~readonly
    ~idempotent
    ~mcp_context_required
    meta
;;

let with_required_permission required_permission meta =
  { meta with required_permission }
;;

let readonly_tool =
  with_execution_policy
    ~readonly:true
    ~idempotent:false
    (default_metadata ~required_permission:Masc_domain.CanReadState)

let mutating_tool =
  with_execution_policy
    ~readonly:false
    ~idempotent:false
    (default_metadata ~required_permission:Masc_domain.CanBroadcast)

let masc_workspace_tool =
  with_execution_policy
    ~readonly:false
    ~idempotent:false
    (default_metadata ~required_permission:Masc_domain.CanBroadcast)

let read_state_tool = readonly_tool

(* The shared machine's seat: an
   invited Player holds only CanPlayMachine. Loading, ejecting, restoring and
   saving change the game itself, and peek reads what the screen hides, so
   those keep the permissions above. *)
let play_machine_read_tool =
  with_required_permission Masc_domain.CanPlayMachine read_state_tool
let play_machine_tool = with_required_permission Masc_domain.CanPlayMachine mutating_tool
let broadcast_tool = masc_workspace_tool
let add_task_tool = with_required_permission Masc_domain.CanAddTask masc_workspace_tool
let claim_task_tool = with_required_permission Masc_domain.CanClaimTask masc_workspace_tool
let complete_task_tool = with_required_permission Masc_domain.CanCompleteTask masc_workspace_tool
let vote_tool = with_required_permission Masc_domain.CanVote masc_workspace_tool
let init_tool = with_required_permission Masc_domain.CanInit mutating_tool
let reset_tool = with_required_permission Masc_domain.CanReset mutating_tool
let admin_tool = with_required_permission Masc_domain.CanAdmin mutating_tool

let local_runtime_tool operation =
  let policy = Local_runtime_tool_policy.execution_policy operation in
  with_execution_policy
    ~readonly:policy.read_only
    ~idempotent:policy.idempotent
    (default_metadata ~required_permission:policy.required_permission)
;;

let hidden_runtime_tool reason meta =
  {
    meta with
    visibility = Hidden;
    allow_direct_call_when_hidden = true;
    reason = Some reason;
  }

let keeper_shard_permission required_permission =
  hidden_runtime_tool
    "Keeper shard runtime tool; permission is catalog-owned while execution policy is descriptor-owned."
    (default_metadata ~required_permission)
;;

let keeper_shard_read = keeper_shard_permission Masc_domain.CanReadState
let keeper_shard_write = keeper_shard_permission Masc_domain.CanBroadcast
(* A Keeper shard tool that MCP callers also find in tools/list. Its
   execution policy stays descriptor-owned, as for the hidden ones. *)
let public_keeper_shard_read = default_metadata ~required_permission:Masc_domain.CanReadState
let public_keeper_shard_write = default_metadata ~required_permission:Masc_domain.CanBroadcast
let keeper_shard_add_task = keeper_shard_permission Masc_domain.CanAddTask
(* ================================================================ *)
(* Explicit metadata registry                                       *)
(* ================================================================ *)

(* An MSX tool that only reads needs the read permission; one that changes the
   machine or writes a file needs the mutating one. *)
let msx_rows =
  List.map
    (fun tool ->
      ( Msx_tool.name tool
      , Keeper_access_scope.No_keeper
      , if Msx_tool.reads_only tool then read_state_tool else mutating_tool ))
    Msx_tool.all

(* Auth keys of HTTP routes declared [Server_route.Tool { tool_name }]: the
   route resolves the caller's role through the catalog entry of that name.
   They have no schema and no dispatch path, so they are not MCP tools and
   carry no Keeper slot; a route that touches a Keeper judges it itself (RFC
   keeper-events-reach-their-readers D4). *)
let route_auth_rows : (string * metadata) list =
  [
    ("channel_gate", broadcast_tool);
    (* An installation's question is asked of the operator (RFC operator-quiz
       §4.6). A worker token carries [CanBroadcast]; a Keeper answering for the
       operator would put its answer in the operator's record, so the answer
       route sits at [CanAdmin]. *)
    ( "lane_addon_ask_answer_route",
      hidden_runtime_tool
        "Auth key for the installation-question answer HTTP route; no \
         schema, no dispatch path, route-authority only. Admin tier: only \
         the operator answers an installation's question."
        admin_tool );
    (* Taking over a Lane instance's unconfirmed resources records the
       operator's word for what the host cannot observe. A Keeper must not
       record it, so the route sits at [CanAdmin]. *)
    ( "lane_addon_retain_route",
      hidden_runtime_tool
        "Auth key for the Lane retain HTTP route; no schema, no dispatch \
         path, route-authority only. Admin tier: only the operator takes \
         over a Lane instance's resources."
        admin_tool );
    ( "masc_set_param",
      with_required_permission
        Masc_domain.CanAdmin
        (hidden_active
           ~required_permission:Masc_domain.CanAdmin
           "Internal HTTP runtime-parameter mutation route; hidden from the public tool surface.") );
    (* POST /api/v1/prompts. An override replaces a prompt for every keeper the
       runtime serves, so it carries the same admin permission as the other
       fleet-wide mutations here. *)
    ("masc_prompt_override", admin_tool);
  ]

(* Every row names its Keeper slot (RFC keeper-events-reach-their-readers D7,
   도구마다 적는 Keeper 칸): a row without one does not compile. *)
let catalog_rows : (string * Keeper_access_scope.column * metadata) list =
  let open Keeper_access_scope in
  [
    ( "masc_operator_judgment_write", No_keeper,
      hidden_active
        ~required_permission:Masc_domain.CanAdmin
        "Internal operator-judge write path hidden from the default tool list; use for operator judgment experiments and automation." );
    (* Physically removed: masc_interrupt, masc_approve, masc_reject,
       masc_pending_interrupts, masc_branch (masc-checkpoint CLI removed,
       #4709/#4734), operator_judgment_latest, hat_wear, hat_status,
       encryption_*, generate_key, tempo*, cost_log, cost_report (#4709/#4757). *)
    (* Explicit execution metadata for registered tools. *)
    ("masc_status", No_keeper, read_state_tool);
    ("masc_tasks", No_keeper, read_state_tool);
    ("masc_messages", No_keeper, with_semantic_flags ~mcp_context_required:true read_state_tool);
    ("masc_lane_attach", Resolves_keeper, mutating_tool);
    ("masc_lane_declaration_read", No_keeper, read_state_tool);
    ("masc_lane_declaration_save", No_keeper, mutating_tool);
    ("masc_lane_updates", Resolves_keeper, mutating_tool);
    ("masc_lane_inspect", Carries_keepers, read_state_tool);
    ("masc_lane_observe", Resolves_keeper, mutating_tool);
    ("masc_lane_slice", Carries_keepers, read_state_tool);
    ("masc_lane_detach", Resolves_keeper, mutating_tool);
    ("masc_lane_evidence", Names_keeper { argument = "keeper_name"; scope = Private_mutate }, mutating_tool);
    ("masc_lane_act", Resolves_keeper, mutating_tool);
    ("masc_lane_action_status", Resolves_keeper, read_state_tool);
    ("keeper_candle_balance", Own_keepers, mutating_tool);
    ("keeper_candle_catalog", No_keeper, read_state_tool);
    ("keeper_candle_purchase", Own_keepers, mutating_tool);
    ("keeper_candle_equip", Own_keepers, mutating_tool);
    ("keeper_candle_gift", Carries_keepers, mutating_tool);
    ("keeper_pull_requests_list", No_keeper, read_state_tool);
    ("masc_dos_screen", No_keeper, play_machine_read_tool);
    ("masc_dos_meta", No_keeper, read_state_tool);
    ("masc_dos_inventory", No_keeper, read_state_tool);
    ("masc_dos_peek", No_keeper, read_state_tool);
    ("masc_dos_load", No_keeper, mutating_tool);
    ("masc_dos_pass", No_keeper, play_machine_tool);
    ("masc_play_room", No_keeper, play_machine_tool);
    ("masc_dos_save", No_keeper, mutating_tool);
    ("masc_dos_delete", No_keeper, mutating_tool);
    ("masc_dos_restore", No_keeper, mutating_tool);
    ("masc_dos_eject", No_keeper, mutating_tool);
    ("masc_dos_step", No_keeper, play_machine_tool);
    ("masc_dos_press", No_keeper, play_machine_tool);
    ("masc_dos_click", No_keeper, mutating_tool);
    ("masc_dos_type", No_keeper, play_machine_tool);
    ("masc_agent_card", No_keeper, read_state_tool);
    ("masc_dashboard", No_keeper, read_state_tool);
    ("masc_board_list", No_keeper, read_state_tool);
    ("masc_board_post_get", No_keeper, read_state_tool);
    ("masc_board_curation_read", No_keeper, read_state_tool);
    ( "masc_board_curation_submit", No_keeper,
      broadcast_tool );
    ("masc_tool_help", No_keeper, read_state_tool);
    ("masc_transition", No_keeper, complete_task_tool);
    ("masc_plan_set_task", No_keeper, broadcast_tool);
    ("masc_broadcast", No_keeper, with_semantic_flags ~mcp_context_required:true broadcast_tool);
    (* Run schemas register from tool_run.ml; catalog still owns early auth metadata.
       7 dead admin tools (masc_execute_dry_run, masc_admin_cleanup,
       masc_admin_reset, masc_gc_force, masc_workspace_delete, masc_force_unbind,
       masc_execute) removed — no dispatch path, no schema, no caller. *)
    ( "masc_operator_action", No_keeper,
      with_required_permission
        Masc_domain.CanAdmin
        (hidden_active
           ~required_permission:Masc_domain.CanAdmin
           "Internal operator-action route; hidden from the public tool surface.") );
    ( "masc_operator_task_recovery_resolve", No_keeper,
      with_execution_policy
        ~readonly:false
        ~idempotent:false
        (with_required_permission
           Masc_domain.CanAdmin
           (hidden_active
           ~allow_direct_call_when_hidden:false
           ~required_permission:Masc_domain.CanAdmin
           "Operator-profile-only exact owner/version recovery or awaiting_verification original reconciliation of one Task.")) );
    (* Catalog-owned permissions for split/lazily registered tool modules. *)
    ("masc_start", No_keeper, with_semantic_flags ~mcp_context_required:true init_tool);
    ("masc_task_history", No_keeper, read_state_tool);
    ("masc_add_task", No_keeper, add_task_tool);
    ("masc_batch_add_tasks", No_keeper, add_task_tool);
    ("masc_task_set_goal", No_keeper, complete_task_tool);
    ("masc_update_priority", No_keeper, complete_task_tool);
    ("masc_heartbeat", No_keeper, broadcast_tool);
    ("masc_goal_list", No_keeper, read_state_tool);
    ("masc_goal_measure", No_keeper, broadcast_tool);
    ("masc_goal_upsert", No_keeper, broadcast_tool);
    ("masc_goal_transition", No_keeper, broadcast_tool);
    ("masc_keeper_list", No_keeper, read_state_tool);
    ("masc_keeper_status", Carries_keepers, read_state_tool);
    ("masc_keeper_sandbox_start", Names_keeper { argument = "name"; scope = Sandbox_or_stop }, broadcast_tool);
    ("masc_keeper_sandbox_stop", Resolves_keeper, mutating_tool);
    ("masc_keeper_delegate", Names_keeper { argument = "target"; scope = Private_mutate }, broadcast_tool);
    ("masc_keeper_delegate_status", Names_keeper { argument = "target"; scope = Private_read }, read_state_tool);
    ("masc_keeper_delegate_status_many", Resolves_keeper, read_state_tool);
    (* Submits an async chat operation (same submit_agent_operation path as
       masc_keeper_delegate); poll masc_keeper_delegate_status for the
       outcome. *)
    ("masc_keeper_msg", Names_keeper { argument = "name"; scope = Private_mutate }, broadcast_tool);
    ("masc_keeper_delegate_cancel", Names_keeper { argument = "target"; scope = Private_mutate }, broadcast_tool);
    ("masc_keeper_delegate_list", Names_keeper { argument = "target"; scope = Private_read }, read_state_tool);
    ("masc_keeper_delegate_targets", No_keeper, read_state_tool);
    ("masc_keeper_audit", Carries_keepers, read_state_tool);
    ("masc_keeper_waiting_inventory", Carries_keepers, read_state_tool);
    ("masc_keeper_up", Names_keeper { argument = "name"; scope = Operator_admin }, admin_tool);
    ("masc_keeper_down", Names_keeper { argument = "name"; scope = Sandbox_or_stop }, admin_tool);
    ("masc_keeper_clear", Names_keeper { argument = "name"; scope = Operator_admin }, admin_tool);
    ("masc_keeper_reset", Names_keeper { argument = "name"; scope = Operator_admin }, reset_tool);
    ("masc_plan_get_task", No_keeper, read_state_tool);
    ("masc_plan_clear_task", No_keeper, broadcast_tool);
    ("masc_config", No_keeper, read_state_tool);
    ("masc_check", No_keeper, read_state_tool);
    ("masc_agent_fitness", No_keeper, read_state_tool);
    ("masc_agent_timeline", Names_keeper { argument = "agent_name"; scope = Private_read }, read_state_tool);
    ("masc_get_metrics", No_keeper, read_state_tool);
    ("masc_operator_snapshot", No_keeper, read_state_tool);
    ("masc_operator_digest", No_keeper, read_state_tool);
    (* Confirming runs the staged action without checking its permission
       again, so it takes the permission staging did. *)
    ("masc_operator_confirm", Resolves_keeper, with_required_permission Masc_domain.CanAdmin broadcast_tool);
    ("masc_runtime_verify", No_keeper, local_runtime_tool Local_runtime_tool_policy.Verify);
    ( "masc_runtime_ollama_probe"
    , No_keeper, local_runtime_tool Local_runtime_tool_policy.Ollama_probe );
    ("masc_decide", No_keeper, local_runtime_tool Local_runtime_tool_policy.Systemone_decide);
    ("masc_board_hearths", No_keeper, read_state_tool);
    ("masc_board_search", No_keeper, read_state_tool);
    ("masc_board_profile", No_keeper, read_state_tool);
    ("masc_board_stats", No_keeper, read_state_tool);
    ("masc_board_sub_board_list", No_keeper, read_state_tool);
    ("masc_board_sub_board_get", No_keeper, read_state_tool);
    ("masc_ask", Own_keepers, broadcast_tool);
    ("masc_ask_status", Own_keepers, read_state_tool);
    ("masc_ask_withdraw", Own_keepers, broadcast_tool);
    ("masc_board_post", No_keeper, broadcast_tool);
    ("masc_board_post_update", No_keeper, broadcast_tool);
    ("masc_board_comment", No_keeper, broadcast_tool);
    ("masc_board_vote", No_keeper, vote_tool);
    ("masc_board_comment_vote", No_keeper, vote_tool);
    ("masc_board_reaction", No_keeper, vote_tool);
    ("masc_board_sub_board_create", No_keeper, broadcast_tool);
    ("masc_board_sub_board_update", No_keeper, broadcast_tool);
    ("masc_board_sub_board_delete", No_keeper, broadcast_tool);
    ("masc_board_cleanup", No_keeper, admin_tool);
    ("masc_board_delete", No_keeper, admin_tool);
    (* task-1758/#39356: author self-service tier, same [require_post_author]
       handler gate as sub_board_delete above -- reversible state, not the
       permanent post-plus-comments-plus-votes removal [masc_board_delete]
       does, so it stays at the ordinary keeper tier rather than admin_tool. *)
    ("masc_board_close", No_keeper, broadcast_tool);
    ("masc_board_reopen", No_keeper, broadcast_tool);
    ("masc_gc", No_keeper, admin_tool);
    (* Volume reclamation deletes retired keepers' disks; the report-only
       call shares the tier so the tool is one surface, not two. *)
    ("masc_sandbox_volume_gc", No_keeper, admin_tool);
    ("masc_pause_status", No_keeper, read_state_tool);
    ("masc_run_get", No_keeper, broadcast_tool);
    ("masc_run_list", No_keeper, read_state_tool);
    ("masc_run_init", No_keeper, broadcast_tool);
    ("masc_run_plan", No_keeper, broadcast_tool);
    ("masc_schedule_create", Names_keeper { argument = "keeper_name"; scope = Private_mutate }, broadcast_tool);
    ("masc_schedule_update", Resolves_keeper, broadcast_tool);
    ("masc_schedule_list", Carries_keepers, read_state_tool);
    ("masc_schedule_get", Resolves_keeper, read_state_tool);
    ("masc_schedule_cancel", Resolves_keeper, broadcast_tool);
    (* Notes (task-381): appends are mutations like the other schedule writes;
       listing notes is a read. *)
    ("masc_schedule_note_add", Resolves_keeper, broadcast_tool);
    ("masc_schedule_notes_list", Resolves_keeper, read_state_tool);
    (* A Lane action is scheduled and replaced through its own pair, with the
       same permission as the Keeper wake pair. *)
    ("masc_schedule_lane_act_create", Resolves_keeper, broadcast_tool);
    ("masc_schedule_lane_act_update", Resolves_keeper, broadcast_tool);
    (* Keeper-only: the language server belongs to the turn's pool, and the
       MCP boundary has no turn to end it. *)
    ( "keeper_code_query", Own_keepers,
      hidden_runtime_tool
        "Keeper code-query runtime tool; it asks the turn's language server, so it is \
         callable from a keeper and hidden from the public MCP schema surface."
        read_state_tool );
    ("masc_fusion", Own_keepers, broadcast_tool);
    ("masc_fusion_status", Own_keepers, read_state_tool);
    ("masc_fusion_decision", Own_keepers, broadcast_tool);
    ("masc_wiki_list", No_keeper, read_state_tool);
    ("masc_wiki_read", No_keeper, read_state_tool);
    ("masc_wiki_create", No_keeper, broadcast_tool);
    ("masc_wiki_update", No_keeper, broadcast_tool);
    ("masc_wiki_search", No_keeper, read_state_tool);
    ("masc_wiki_lint", No_keeper, read_state_tool);
    ( "keeper_tasks_list", No_keeper,
      hidden_runtime_tool
        "Keeper task-list runtime tool; callable but hidden from the public MCP schema surface."
        read_state_tool );
    ( "keeper_task_claim", No_keeper,
      hidden_runtime_tool
        "Keeper task-claim runtime tool; callable but hidden from the public MCP schema surface."
        claim_task_tool );
    ( "keeper_task_done", No_keeper,
      hidden_runtime_tool
        "Keeper task-completion runtime tool; callable but hidden from the public MCP schema surface."
        complete_task_tool );
    ( "keeper_task_cancel", No_keeper,
      (* Same permission as the release beside it, for the same reason: both
         reach [masc_transition], and a different one here would let the same
         request succeed on one surface and fail on the other. *)
      hidden_runtime_tool
        "Keeper task-cancel runtime tool; callable but hidden from the public MCP schema surface."
        complete_task_tool );
    ( "keeper_task_release", No_keeper,
      (* Same permission as [masc_transition], whose release action this
         covers: picking a different one would let the same release succeed
         on one surface and fail on the other. *)
      hidden_runtime_tool
        "Keeper task-release runtime tool; callable but hidden from the public MCP schema surface."
        complete_task_tool );
    ( "keeper_tools_list", Own_keepers,
      hidden_runtime_tool
        "Keeper tool-list runtime tool; callable but hidden from the public MCP schema surface."
        read_state_tool );
    ( "keeper_capability_search", Own_keepers,
      hidden_runtime_tool
        "Keeper capability-search runtime tool; callable but hidden from the public MCP schema surface."
        read_state_tool );
    (* Keeper shard schemas are registered directly by [Unified_tool_registry],
       not through [Tool_spec].  Their callable names still need an explicit
       permission authority here; descriptor policy remains the SSOT for
       execution axes such as readonly/idempotent. *)
    ("keeper_lane_status", Own_keepers, keeper_shard_read);
    (* Fork status only reads the durable journal. *)
    ("keeper_fork", Own_keepers, keeper_shard_write);
    ("keeper_fork_status", Own_keepers, keeper_shard_read);
    ("keeper_fork_cancel", Own_keepers, keeper_shard_write);
    (* Group check runs. Status only reads the run record. *)
    ("keeper_check_start", Own_keepers, keeper_shard_write);
    ("keeper_check_status", Own_keepers, keeper_shard_read);
    ("keeper_check_cancel", Own_keepers, keeper_shard_write);
    (* Owned isolated jobs. [keeper_job_result] only reads stored records;
       start and cancel create or change a job, and status persists reconciled
       evidence, so those three are writes. *)
    ("keeper_job_result", Own_keepers, keeper_shard_read);
    ("keeper_job_start", Own_keepers, keeper_shard_write);
    ("keeper_job_status", Own_keepers, keeper_shard_write);
    ("keeper_job_cancel", Own_keepers, keeper_shard_write);
    (* Ending the turn on a background receipt records the wait in the
       conversation's execution record, so the call is a write. *)
    ("keeper_receipt_wait", Own_keepers, keeper_shard_write);
    ("keeper_context_status", Own_keepers, keeper_shard_read);
    ("keeper_artifact_read", No_keeper, keeper_shard_read);
    ("keeper_artifact_publish", Own_keepers, keeper_shard_write);
    ("keeper_artifact_draft", Own_keepers, keeper_shard_write);
    ("keeper_skill_validate", Own_keepers, keeper_shard_read);
    ("keeper_identity_link", Own_keepers, keeper_shard_read);
    ("keeper_identity_resource", Own_keepers, keeper_shard_read);
    ("keeper_skill_publish", Own_keepers, keeper_shard_write);
    ("keeper_skill_update", Own_keepers, keeper_shard_write);
    ("keeper_artifact_transfer", Own_keepers, keeper_shard_write);
    (* Both vision tools only read: [keeper_image_read] returns an owned
       image's pixels and never writes one, so it shares the read authority
       with the delegation beside it. It was registered as a schema without
       an entry here, so [metadata] fell back to the unclassified policy
       below: [default_metadata] at CanAdmin. A Keeper's shard read authority
       is CanReadState, so the tool stayed unreachable for the lane that
       needed it while an operator could still call it. *)
    ("keeper_analyze_image", Own_keepers, keeper_shard_read);
    ("keeper_image_read", Own_keepers, keeper_shard_read);
    (* [keeper_generate_image] invokes paid external image generation APIs and
       writes durable blobs into [Attachment_store], so it requires write
       authority. *)
    ("keeper_generate_image", Own_keepers, keeper_shard_write);
    (* [keeper_music_render] stores the files it renders as the Keeper's
       attachments, so it requires write authority. *)
    ("keeper_music_render", Own_keepers, keeper_shard_write);
    (* The browser host tools are the browser surface for MCP callers too;
       a browser Add-on's own export is called only by this host. *)
    ("masc_browser_tabs", No_keeper, public_keeper_shard_read);
    ("masc_browser_read", No_keeper, public_keeper_shard_read);
    ("masc_browser_session", No_keeper, public_keeper_shard_write);
    ("masc_browser_goto", No_keeper, public_keeper_shard_write);
    ("masc_browser_act", No_keeper, public_keeper_shard_write);
    ("masc_browser_interact", No_keeper, public_keeper_shard_write);
    ("masc_web_search", No_keeper, keeper_shard_read);
    ("masc_web_fetch", No_keeper, keeper_shard_read);
    ("masc_file_list", Own_keepers, keeper_shard_read);
    ("masc_file_upload", Own_keepers, keeper_shard_write);
    ("masc_file_delete", Own_keepers, keeper_shard_write);
    ("keeper_workspace_memory_read", No_keeper, keeper_shard_read);
    ("keeper_memory_search", Own_keepers, keeper_shard_read);
    ("keeper_memory_select", Own_keepers, keeper_shard_read);
    ("keeper_memory_retract", Own_keepers, keeper_shard_write);
    ("keeper_memory_write", Own_keepers, keeper_shard_write);
    ("keeper_constitution_write", No_keeper, keeper_shard_write);
    ("keeper_constitution_remove", No_keeper, keeper_shard_write);
    ("keeper_constitution_read", No_keeper, keeper_shard_read);
    ("keeper_wiki_search", No_keeper, keeper_shard_read);
    ("keeper_wiki_read", No_keeper, keeper_shard_read);
    ("keeper_surface_read", Own_keepers, keeper_shard_read);
    ("keeper_surface_post", Own_keepers, keeper_shard_write);
    ("keeper_surface_react", Own_keepers, keeper_shard_write);
    ("keeper_surface_start_thread", Own_keepers, keeper_shard_write);
    ("keeper_surface_slack_session", Own_keepers, keeper_shard_write);
    ("keeper_ide_annotate", Own_keepers, keeper_shard_write);
    ("keeper_voice_speak", Own_keepers, keeper_shard_write);
    ("keeper_voice_listen", Own_keepers, keeper_shard_write);
    ("keeper_voice_agent", Own_keepers, keeper_shard_read);
    ("keeper_tasks_audit", No_keeper, keeper_shard_read);
    ("keeper_broadcast", No_keeper, keeper_shard_write);
    ("keeper_task_create", No_keeper, keeper_shard_add_task);
    ("tool_edit_file", Own_keepers, keeper_shard_write);
    ("tool_write_file", Own_keepers, keeper_shard_write);
    ( "tool_execute", Own_keepers,
      hidden_runtime_tool
        "Typed command-execution runtime tool; callable but hidden from the public MCP schema surface."
        mutating_tool );
    ( "tool_read_file", Own_keepers,
      hidden_runtime_tool
        "Structured file-read runtime tool; callable but hidden from the public MCP schema surface."
        read_state_tool );
    ( "tool_search_files", Own_keepers,
      hidden_runtime_tool
        "Structured code-search runtime tool; callable but hidden from the public MCP schema surface."
        read_state_tool );
  ]
  @ msx_rows

let explicit_metadata =
  List.map
    (fun (name, (_ : Keeper_access_scope.column), metadata) -> name, metadata)
    catalog_rows
  @ route_auth_rows

let keeper_columns : (string, Keeper_access_scope.column) Hashtbl.t =
  let table = Hashtbl.create 256 in
  List.iter
    (fun (name, column, (_ : metadata)) -> Hashtbl.replace table name column)
    catalog_rows;
  table

let keeper_column name = Hashtbl.find_opt keeper_columns name

(* ================================================================ *)
(* Runtime metadata table (O(1) lookup, seeded from explicit list)  *)
(* ================================================================ *)

let metadata_mutex = Stdlib.Mutex.create ()
let metadata_table : (string, metadata) Hashtbl.t = Hashtbl.create 256
let () = List.iter (fun (n, m) -> Hashtbl.replace metadata_table n m) explicit_metadata

(* Every name this catalog has an opinion about, static entries and anything
   registered at load time alike. The contract tests need it because the
   schema lists they used to walk are not the same set: the catalog decides
   admission for tools whose schemas live outside Config's front door, and a
   corpus built from those lists never visits them. *)
let known_names () =
  Stdlib.Mutex.protect metadata_mutex (fun () ->
    Hashtbl.fold (fun name _ acc -> name :: acc) metadata_table [])
  |> List.sort_uniq String.compare
;;

let register_metadata_for_testing name (meta : metadata) =
  Stdlib.Mutex.protect metadata_mutex (fun () ->
    Hashtbl.replace metadata_table name meta)

let register_runtime_metadata name (meta : metadata) =
  Stdlib.Mutex.protect metadata_mutex (fun () ->
    match Hashtbl.find_opt metadata_table name with
    | None ->
      Error
        (Printf.sprintf
           "tool %s has no catalog-owned required permission"
           name)
    | Some authority ->
      Hashtbl.replace
        metadata_table
        name
        { meta with required_permission = authority.required_permission };
      Ok ())

let registered_metadata name =
  Stdlib.Mutex.protect metadata_mutex (fun () ->
    Hashtbl.find_opt metadata_table name)

module For_testing = struct
  let register_metadata = register_metadata_for_testing
end

(* ================================================================ *)
(* Public MCP surface — delegates to Tool_catalog_surfaces (SSOT)   *)
(* ================================================================ *)

module String_set = Set_util.StringSet

let public_mcp_set : String_set.t =
  String_set.of_list Tool_catalog_surfaces.public_mcp_surface_tools

let is_public_mcp name = String_set.mem name public_mcp_set

(* ================================================================ *)
(* Metadata lookup                                                  *)
(* ================================================================ *)

let metadata name =
  Stdlib.Mutex.protect metadata_mutex (fun () ->
    match Hashtbl.find_opt metadata_table name with
    | Some meta -> meta
    | None ->
      (* An unclassified tool is never granted a worker-capable permission. The
         catalog has no evidence for a narrower policy, so the typed fallback
         is operator-only and registration/authentication still require an
         explicit catalog entry. *)
      let fail_closed = default_metadata ~required_permission:Masc_domain.CanAdmin in
      if is_public_mcp name
      then fail_closed
      else
        (* External MCP discovery remains an explicit public-surface contract.
           It must not be reused as Keeper authorization or model visibility. *)
        { fail_closed with
          visibility = Hidden
        ; allow_direct_call_when_hidden = true
        ; reason = Some "Not on the external MCP discovery surface."
        })

let is_visible ?(include_hidden = false) name =
  let meta = metadata name in
  match meta.visibility with
  | Hidden when include_hidden -> true
  | Hidden -> false
  | Default -> true

let visibility_to_string = function
  | Default -> "default"
  | Hidden -> "hidden"

(* ================================================================ *)
(* JSON metadata helpers                                            *)
(* ================================================================ *)

let implementation_fields =
  [ ("lifecycle", `String "active"); ("implementationStatus", `String "real") ]

let access_fields meta =
  (* Keeper model visibility is descriptor-owned and independent of catalog
     visibility and external MCP surface membership. *)
  let fields =
    [ ("visibility", `String (visibility_to_string meta.visibility))
    ; ( "requiredPermission"
      , `String (Masc_domain.permission_to_string meta.required_permission) )
    ]
  in
  let fields =
    match meta.reason with
    | Some reason -> ("reason", `String reason) :: fields
    | None -> fields
  in
  match meta.mcp_context_required with
  | Some value -> ("mcpContextRequired", `Bool value) :: fields
  | None -> fields

let metadata_to_fields name = access_fields (metadata name) @ implementation_fields

let direct_call_allowed_of_metadata (meta : metadata) =
  match meta.visibility with
  | Default -> true
  | Hidden -> meta.allow_direct_call_when_hidden

(* The fallback in [metadata] is a fail-closed policy, not a fact about the
   tool. An inventory row for a name the catalog does not register reports no
   permission, visibility, reason or direct-call answer. *)
let inventory_metadata_to_fields name =
  match registered_metadata name with
  | Some meta ->
    ("direct_call_allowed", `Bool (direct_call_allowed_of_metadata meta))
    :: (access_fields meta @ implementation_fields)
  | None -> implementation_fields

let allow_direct_call name = direct_call_allowed_of_metadata (metadata name)
