(** Runtime dispatch for descriptor-backed agent tools. *)

open Keeper_tool_descriptor

(* Optional Eio resource fields.
   When set, descriptor handlers like masc_keeper_msg / masc_keeper_up /
   masc_operator_* can call into Eio-bound
   primitives (start_keepalive, Owner operation submission, LLM-call fibers,
   Operator_control.context) without re-introducing dispatch-ref
   plumbing.  Default = [None]; callers without Eio context (AGENT_CORE handler,
   tests) leave them unset and the Eio-bound descriptor handlers return
   a typed "Eio context not provided" failure instead of crashing. *)
type context =
  { config : Workspace.config
  ; meta : Keeper_meta_contract.keeper_meta
  ; publication_recovery :
      Keeper_publication_recovery_availability.turn_context
  ; ctx_work : Keeper_types.working_context
  ; turn_sandbox_factory : Keeper_sandbox_factory.t option
  ; sw : Eio.Switch.t option
  ; clock : float Eio.Time.clock_ty Eio.Resource.t option
  ; proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option
  ; mcp_session_id : string option
  ; continuation_channel : Keeper_continuation_channel.t option
    (* The connector conversation the current turn started from,
       so async tools (masc_fusion) can route their completion wake back to
       the originating channel. [None] on non-connector turns and on callers
       without turn context (AGENT_CORE handler defaults, tests). *)
  ; principal : Outside_text_writer.principal option
  ; gate_context : (unit -> Keeper_gate.causal_context) option
    (* Exact outer-turn evidence for contextual Gate judgment. Runtime handlers
       pass it through without inspecting the snapshot. *)
  ; turn_ref : Ids.Turn_ref.t option
    (* The outer Keeper turn this call belongs to, for tools that record
       per-turn evidence. [None] on callers without turn context (tests,
       direct dispatch). *)
  ; gate_grant : Keeper_gate.cycle_grant option
    (* Exact human decision delivered to this Keeper lane. External-effect
       handlers may consume it only after matching their normalized request. *)
  ; tool_use_id : string option
    (* #35456: the parent agent-core invocation's tool_use_id, carried so
       in-process sub-calls (vision candidate attempts) can join their
       start/termination rows to this call. [None] on callers without
       invocation context (tests, direct dispatch). *)
  ; trace_id : string option
  ; source_context : Keeper_tool_call_log_context.turn_context option
    (** Immutable context captured for this invocation. None means unavailable;
        job ownership never substitutes the Keeper current task. *)
  ; execution_scope : Keeper_execution_scope_id.t option
    (* The chat execution this call runs for: the one whose turn would end on a
       wait the call asks for. [None] on callers that serve no chat execution
       (composition sub-calls, tests, direct dispatch). *)
  ; result_projection : Tool_output.model_projection option
    (* The projection this call's result crosses on its way to the model,
       resolved for the lane running the call. [None] when the caller did not
       resolve a lane (composition sub-calls, tests); see
       [result_projection_for]. *)
  ; capability_surface : Keeper_capability_surface.t
  }

(* A caller that resolved the lane says which projection applies. Without it
   the descriptor's own projection stands, which is the narrower of the two a
   lane can widen it to. *)
let result_projection_for ctx (descriptor : Keeper_tool_descriptor.t) =
  match ctx.result_projection with
  | Some projection -> projection
  | None -> descriptor.model_output_projection
;;

let descriptor_for_internal internal_name =
  match Keeper_tool_descriptor.descriptors_for_internal internal_name with
  | descriptor :: _ -> Some descriptor
  | [] -> None
;;

let handle_filesystem ?prepared_edit ?prepared_write ctx descriptor args =
  match descriptor.Keeper_tool_descriptor.runtime_handler with
  | Tool_read_file ->
    (* The page is cut to what this lane's projection keeps inline, so a full
       page is not stored as a blob that the model sees through a preview. *)
    let model_projection = result_projection_for ctx descriptor in
    Some
      (Keeper_tool_filesystem_runtime.handle_read_file_with_outcome
         ~fits_ceiling:(fun text -> Tool_projection.within_ceiling ~model_projection text)
         ~turn_sandbox_factory:ctx.turn_sandbox_factory
         ~config:ctx.config ~meta:ctx.meta ~args)
  | Tool_edit_file | Tool_write_file ->
    Some
      (Keeper_tool_filesystem_runtime.handle_file_write_with_outcome
         ~turn_sandbox_factory:ctx.turn_sandbox_factory
         ~config:ctx.config
         ~meta:ctx.meta
         ~publication_recovery:ctx.publication_recovery
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ?prepared_edit ?prepared_write
         ~args
         ())
  | Tool_ide_annotate ->
    Some
      (Keeper_tool_ide_runtime.handle_ide_annotate_with_outcome
         ~turn_sandbox_factory:ctx.turn_sandbox_factory
         ~config:ctx.config
         ~meta:ctx.meta
         ~publication_recovery:ctx.publication_recovery
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~args
         ())
  | Tool_execute
  | Tool_search_files
  | Tool_lane_status
  | Tool_tools_list
  | Tool_capability_search
  | Tool_context_status
  | Tool_peer_artifact
  | Tool_artifact_read
  | Tool_skill_validate
  | Tool_identity_link
  | Tool_identity_resource
  | Tool_artifact_draft | Tool_artifact_publish | Tool_skill_publish
  | Tool_skill_update
  | Tool_workspace_memory_read
  | Tool_memory_search
  | Tool_memory_select
  | Tool_memory_retract
  | Tool_memory_write
  | Tool_constitution_write
  | Tool_constitution_read
  | Tool_constitution_remove
  | Tool_wiki_search
  | Tool_wiki_read
  | Tool_surface_read
  | Tool_surface_post
  | Tool_surface_react
  | Tool_surface_start_thread
  | Tool_surface_slack_session
  | Tool_voice_dispatch
  | Tool_task_dispatch
  | Tool_board_dispatch
  | Tool_masc_task_dispatch
  | Tool_masc_plan_dispatch
  | Tool_masc_run_dispatch
  | Tool_masc_agent_dispatch
  | Tool_masc_workspace_dispatch
  | Tool_masc_misc_dispatch
  | Tool_web_search
  | Tool_web_fetch
  | Tool_browser_tabs
  | Tool_browser_read
  | Tool_browser_session
  | Tool_browser_goto
  | Tool_browser_act
  | Tool_browser_interact
  | Tool_masc_agent_timeline_dispatch
  | Tool_masc_schedule_dispatch
  | Tool_keeper_fork_dispatch
  | Tool_keeper_check_dispatch
  | Tool_keeper_job_dispatch
  | Tool_keeper_code_query_dispatch
  | Tool_receipt_wait
  | Tool_masc_keeper_dispatch
  | Tool_masc_fusion_dispatch
  | Tool_masc_fusion_status
  | Tool_masc_fusion_decision
  | Tool_masc_file_dispatch
  | Tool_masc_wiki_dispatch
  | Tool_masc_local_runtime_dispatch
  | Tool_lane_addon _
  | Tool_analyze_image | Tool_read_image | Tool_generate_image | Tool_music_render -> None
;;

(* Shell IR mechanics live under the Execute owner; Grep workspace operations
   live under their own owner. Descriptor routing selects those owners here. *)
let handle_shell_ir ctx ~(dispatch : Keeper_shell_tool_command.dispatch) ~defer descriptor
    args =
  match descriptor.Keeper_tool_descriptor.runtime_handler with
  | Tool_execute ->
      (* [dispatch] routes a [masc] stage through this turn's context. A
         background run outlives the turn, so it has no turn to look a tool up
         in, and it refuses the stage as a lane without a turn does. *)
      let shell_ir_rewrite =
        match defer with
        | Some _ -> Keeper_shell_tool_command.refuse_reserved_command
        | None ->
          Keeper_shell_tool_command.rewrite
            ~lookup:descriptor_for_internal
            ~dispatch
      in
      Some
        (Keeper_tool_execute_runtime.handle_tool_execute_with_outcome
           ~turn_sandbox_factory:ctx.turn_sandbox_factory
         ~config:ctx.config
         ~meta:ctx.meta
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ?defer
         ~shell_ir_rewrite
         ~result_projection:(result_projection_for ctx descriptor)
         ~args
         ())
  | Tool_search_files ->
    Some
      (Keeper_workspace_ops.handle_tool_search_files_with_outcome
         ~turn_sandbox_factory:ctx.turn_sandbox_factory
         ~config:ctx.config
         ~meta:ctx.meta
         ~args)
  | Tool_read_file
  | Tool_edit_file
  | Tool_write_file
  | Tool_lane_status
  | Tool_tools_list
  | Tool_capability_search
  | Tool_context_status
  | Tool_peer_artifact
  | Tool_artifact_read
  | Tool_skill_validate
  | Tool_identity_link
  | Tool_identity_resource
  | Tool_artifact_draft | Tool_artifact_publish | Tool_skill_publish
  | Tool_skill_update
  | Tool_workspace_memory_read
  | Tool_memory_search
  | Tool_memory_select
  | Tool_memory_retract
  | Tool_memory_write
  | Tool_constitution_write
  | Tool_constitution_read
  | Tool_constitution_remove
  | Tool_wiki_search
  | Tool_wiki_read
  | Tool_surface_read
  | Tool_surface_post
  | Tool_surface_react
  | Tool_surface_start_thread
  | Tool_surface_slack_session
  | Tool_ide_annotate
  | Tool_voice_dispatch
  | Tool_task_dispatch
  | Tool_board_dispatch
  | Tool_masc_task_dispatch
  | Tool_masc_plan_dispatch
  | Tool_masc_run_dispatch
  | Tool_masc_agent_dispatch
  | Tool_masc_workspace_dispatch
  | Tool_masc_misc_dispatch
  | Tool_web_search
  | Tool_web_fetch
  | Tool_browser_tabs
  | Tool_browser_read
  | Tool_browser_session
  | Tool_browser_goto
  | Tool_browser_act
  | Tool_browser_interact
  | Tool_masc_agent_timeline_dispatch
  | Tool_masc_schedule_dispatch
  | Tool_keeper_fork_dispatch
  | Tool_keeper_check_dispatch
  | Tool_keeper_job_dispatch
  | Tool_keeper_code_query_dispatch
  | Tool_receipt_wait
  | Tool_masc_keeper_dispatch
  | Tool_masc_fusion_dispatch
  | Tool_masc_fusion_status
  | Tool_masc_fusion_decision
  | Tool_masc_file_dispatch
  | Tool_masc_wiki_dispatch
  | Tool_masc_local_runtime_dispatch
  | Tool_lane_addon _
  | Tool_analyze_image | Tool_read_image | Tool_generate_image | Tool_music_render -> None
;;

let handle_in_process ctx descriptor args =
  let name = descriptor.Keeper_tool_descriptor.internal_name in
  match descriptor.Keeper_tool_descriptor.runtime_handler with
  | Tool_lane_addon export ->
    Some
      (if Keeper_capability_surface.admits ctx.capability_surface descriptor
       then
         Keeper_lane_addon_runtime.call_admitted ~config:ctx.config ~keeper_name:ctx.meta.name
           ~surface:ctx.capability_surface ~export ~arguments:args
       else
         Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect
           "Lane Add-on export is outside the frozen capability surface")
  | Tool_lane_status ->
    Some
      (Keeper_tool_execution.success_data
         (Keeper_tool_lane_status.handle ~config:ctx.config ~meta:ctx.meta ~args))
  | Tool_tools_list ->
    Some
      (Keeper_tool_in_process_runtime.handle_tools_list
         ~capability_surface:ctx.capability_surface
         ~args
         ())
  | Tool_capability_search ->
    Some
      (Keeper_tool_in_process_runtime.handle_capability_search
         ~capability_surface:ctx.capability_surface
         ~args
         ())
  | Tool_context_status ->
    Some
      (Keeper_tool_in_process_runtime.handle_context_status_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~ctx_work:ctx.ctx_work
         ~args)
  | Tool_peer_artifact ->
    Some (Keeper_peer_artifact.handle ~config:ctx.config ~meta:ctx.meta
      ~turn_sandbox_factory:ctx.turn_sandbox_factory ~args
      ~write:(fun args -> Keeper_tool_filesystem_runtime.handle_file_write_with_outcome
        ~turn_sandbox_factory:ctx.turn_sandbox_factory ~config:ctx.config ~meta:ctx.meta
        ~publication_recovery:ctx.publication_recovery
        ?continuation_channel:ctx.continuation_channel ?gate_context:ctx.gate_context
        ?gate_grant:ctx.gate_grant ~args ()))
  | Tool_artifact_read ->
    Some
      (Keeper_artifact_read.handle
         ~base_path:ctx.config.base_path
         ~args)
  | Tool_skill_validate ->
    Some
      (Keeper_skill_validate.handle
         ~descriptors:(Keeper_capability_surface.descriptors ctx.capability_surface)
         ~draft_context:(Some (ctx.capability_surface, ctx.meta.name))
         ~config:ctx.config
         ~args)
  | Tool_identity_link ->
    Some
      (Keeper_identity_link.handle ~config:ctx.config ~keeper_name:ctx.meta.name
         ~dashboard_url:Notify.dashboard_url ~args)
  (* A read is held to the ceiling of the projection this call's result
     crosses, as a tool that pages its output is. *)
  | Tool_identity_resource ->
    Some
      (Keeper_identity_resource.handle ~config:ctx.config ~keeper_name:ctx.meta.name
         ?clock:ctx.clock
         ~inline_ceiling_bytes:(fun () ->
            Tool_output.inline_ceiling_bytes (result_projection_for ctx descriptor))
         ~args ())
  | Tool_artifact_draft ->
    Some (Keeper_artifact_draft.handle ~base_path:ctx.config.base_path
      ~public_base:(Env_config_core.masc_http_base_url_opt ()) ~keeper:ctx.meta.name ~args ())
  | Tool_artifact_publish ->
    Some (Keeper_artifact_publish.handle ~base_path:ctx.config.base_path
      ~public_base:(Env_config_core.masc_http_base_url_opt ()) ~author:ctx.meta.name ~args)
  | Tool_skill_publish ->
    Some
      (Keeper_skill_publish.handle
         ~capability_surface:(Some ctx.capability_surface)
         ~descriptors:(Keeper_capability_surface.descriptors ctx.capability_surface)
         ~config:ctx.config
         ~keeper_name:ctx.meta.name
         ~args)
  | Tool_skill_update ->
    Some
      (Keeper_skill_update.handle
         ~capability_surface:(Some ctx.capability_surface)
         ~descriptors:(Keeper_capability_surface.descriptors ctx.capability_surface)
         ~config:ctx.config
         ~keeper_name:ctx.meta.name
         ~args)
  | Tool_workspace_memory_read ->
    Some (Keeper_workspace_memory_read.handle ~base_path:ctx.config.base_path ~args)
  | Tool_memory_select ->
    Some (Keeper_memory_select.handle ?turn_ref:ctx.turn_ref ~clock:ctx.clock
      ~config:ctx.config ~meta:ctx.meta ~args ())
  | Tool_memory_search ->
    Some
      (Keeper_tool_memory_runtime.keeper_memory_search_with_outcome
         ?turn_ref:ctx.turn_ref
         ?clock:ctx.clock
         ~config:ctx.config
         ~meta:ctx.meta
         ~ctx_work:ctx.ctx_work
         ~args
         ())
  | Tool_memory_retract ->
    Some
      (Keeper_tool_in_process_runtime.handle_memory_retract_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~args)
  | Tool_memory_write ->
    Some
      (Keeper_tool_in_process_runtime.handle_memory_write_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~args)
  | Tool_constitution_write ->
    Some
      (Keeper_tool_in_process_runtime.handle_constitution_write_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~args)
  | Tool_constitution_read ->
    Some (Keeper_tool_constitution_runtime.read_with_outcome ~config:ctx.config)
  | Tool_constitution_remove ->
    Some
      (Keeper_tool_in_process_runtime.handle_constitution_remove_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~args)
  | Tool_wiki_search ->
    Some
      (Keeper_tool_in_process_runtime.handle_wiki_search_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~args)
  | Tool_wiki_read ->
    Some
      (Keeper_tool_in_process_runtime.handle_wiki_read_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~args)
  | Tool_surface_read ->
    Some
      (Keeper_tool_in_process_runtime.handle_surface_read_with_outcome
         ~config:ctx.config
         ~continuation_channel:ctx.continuation_channel
         ~meta:ctx.meta
         ~principal:
           (match ctx.principal with
            | Some principal -> principal
            | None -> Outside_text_laws.Nobody)
         ~args)
  | Tool_surface_post ->
    Some
      (Keeper_tool_in_process_runtime.handle_surface_post_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ?turn_ref:ctx.turn_ref
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~args
         ())
  | Tool_surface_start_thread ->
    Some
      (Keeper_tool_in_process_runtime.handle_surface_start_thread_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~args
         ())
  | Tool_surface_react ->
    Some
      (Keeper_tool_in_process_runtime.handle_surface_react_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~args
         ())
  | Tool_surface_slack_session ->
    Some
      (Keeper_tool_in_process_runtime.handle_surface_slack_session_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~args
         ())
  | Tool_voice_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_voice_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~name
         ~args
         ())
  | Tool_task_dispatch ->
    Some
      (Keeper_tool_task_runtime.handle_keeper_task_tool_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~name
         ~args)
  | Tool_board_dispatch ->
    Some
      (Keeper_tool_board_runtime.handle_board_tool_with_outcome
         ~meta:ctx.meta
         ~turn_ref:ctx.turn_ref
         ~result_projection:(result_projection_for ctx descriptor)
         ~name
         ~args)
  | Tool_masc_task_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_task_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~name
         ~args)
  | Tool_masc_plan_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_plan_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~name
         ~args)
  | Tool_masc_run_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_run_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~name
         ~args)
  | Tool_masc_agent_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_agent_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~name
         ~args)
  | Tool_masc_workspace_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_workspace_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~name
         ~args)
  | Tool_masc_misc_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_misc_with_outcome
         ~source_context:ctx.source_context
         ~continuation_channel:ctx.continuation_channel
         ?turn_ref:ctx.turn_ref
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~config:ctx.config
         ~meta:ctx.meta
         ~name
         ~args
         ())
  | Tool_web_search ->
    Some
      (Keeper_tool_in_process_runtime.handle_web_search_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~args
         ())
  | Tool_web_fetch ->
    Some
      (Keeper_tool_in_process_runtime.handle_web_fetch_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~args
         ())
  | Tool_browser_tabs ->
    Some (Keeper_tool_in_process_runtime.handle_browser_tabs_with_outcome ~config:ctx.config ~meta:ctx.meta ~args)
  | Tool_browser_read ->
    Some (Keeper_tool_in_process_runtime.handle_browser_read_with_outcome ~config:ctx.config ~meta:ctx.meta ~args)
  | Tool_browser_session ->
    Some (Keeper_tool_in_process_runtime.handle_browser_session_with_outcome ~config:ctx.config ~meta:ctx.meta ~args)
  | Tool_browser_goto ->
    Some (Keeper_tool_in_process_runtime.handle_browser_goto_with_outcome ~config:ctx.config ~meta:ctx.meta ~args)
  | Tool_browser_act ->
    Some (Keeper_tool_in_process_runtime.handle_browser_act_with_outcome
      ~turn_sandbox_factory:ctx.turn_sandbox_factory ~config:ctx.config ~meta:ctx.meta ~args)
  | Tool_browser_interact ->
    Some (Keeper_tool_in_process_runtime.handle_browser_interact_with_outcome ~config:ctx.config ~meta:ctx.meta ~args)
  | Tool_masc_agent_timeline_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_agent_timeline_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~name
         ~args)
  | Tool_keeper_fork_dispatch ->
    Some (Keeper_fork_tool.handle ~config:ctx.config ~meta:ctx.meta
      ~continuation_channel:ctx.continuation_channel
      ~source_context:ctx.source_context ~tool_use_id:ctx.tool_use_id
      ~turn_ref:ctx.turn_ref ~trace_id:ctx.trace_id ~name ~args)
  | Tool_keeper_check_dispatch ->
    Some (Keeper_check_run_tool.handle ~config:ctx.config ~meta:ctx.meta
      ~continuation_channel:ctx.continuation_channel ~name ~args)
  | Tool_keeper_job_dispatch ->
    Some (Keeper_owned_job_runtime.handle ~config:ctx.config ~meta:ctx.meta
      ~continuation_channel:ctx.continuation_channel
      ~source_context:ctx.source_context ~tool_use_id:ctx.tool_use_id
      ~turn_ref:ctx.turn_ref ~trace_id:ctx.trace_id ~name ~args)
  | Tool_keeper_code_query_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_keeper_code_query_with_outcome
         ~turn_sandbox_factory:ctx.turn_sandbox_factory
         ~config:ctx.config
         ~meta:ctx.meta
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~name
         ~args
         ())
  | Tool_receipt_wait ->
    Some
      (Keeper_tool_receipt_wait.handle
         ~config:ctx.config
         ~meta:ctx.meta
         ~execution_scope:ctx.execution_scope
         ~args)
  | Tool_masc_schedule_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_schedule_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ~result_projection:(result_projection_for ctx descriptor)
         ?continuation_channel:ctx.continuation_channel
         ~name
         ~args
         ())
  | Tool_masc_keeper_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_keeper_with_outcome
         ~publication_recovery_provider:ctx.publication_recovery.provider
         ?sw:ctx.sw
         ?clock:ctx.clock
         ?proc_mgr:ctx.proc_mgr
         ?net:ctx.net
         ?mcp_session_id:ctx.mcp_session_id
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~config:ctx.config
         ~meta:ctx.meta
         ~name
         ~args
         ())
  | Tool_masc_fusion_dispatch ->
    (* sw/net는 핸들러가 Eio_context(서버 root switch + net)에서 직접 해석한다 —
       턴 스코프 ctx.sw를 쓰면 out-of-band 심의가 턴 종료 시 취소된다. *)
    Some
      (Keeper_tool_in_process_runtime.handle_masc_fusion_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ?gate_context:ctx.gate_context
         ?continuation_channel:ctx.continuation_channel
         ~args
         ())
  | Tool_masc_fusion_decision ->
    let result =
      let open Result.Syntax in
      let* proposal = Fusion_decision.parse args |> Result.map_error (fun detail -> Fusion_decision.Rejected detail) in
      let* turn_ref = match ctx.turn_ref with
        | Some turn_ref -> Ok turn_ref
        | None -> Error (Fusion_decision.Rejected "decision requires exact current turn context") in
      Fusion_decision.record ~config:ctx.config ~keeper:ctx.meta.name ~turn_ref proposal in
    Some (match result with
      | Ok recorded -> Keeper_tool_execution.success_data (`Assoc ["ok", `Bool true; "decision", recorded.event;
          "cleanup_warning", (match recorded.cleanup_warning with Some detail -> `String detail | None -> `Null)])
      | Error error -> Keeper_tool_execution.failure ~class_:(Fusion_decision.failure_class error) (Fusion_decision.error_to_string error))
  | Tool_masc_fusion_status ->
    (* read-only: reads the in-memory run registry, no server context needed. *)
    Some
      (Keeper_tool_execution.success
         (Keeper_tool_in_process_runtime.handle_masc_fusion_status
            ~config:ctx.config
            ~meta:ctx.meta
            ~args
            ()))
  | Tool_masc_file_dispatch ->
    (* sw/net는 핸들러가 Eio_context(서버 root switch + net)에서 직접 해석한다
       — fusion과 같은 이유로 업로드가 턴 스코프에 묶이면 안 된다. *)
    Some
      (Keeper_tool_in_process_runtime.handle_masc_file_with_outcome
         ~account_request:
           (Runtime_account_access.keeper_tool_request ~keeper_name:ctx.meta.name)
         ~name
         ~args
         ())
  | Tool_masc_wiki_dispatch ->
    Keeper_tool_registered_runtime.handle_registered_tool_with_outcome
      ~config:ctx.config
      ~keeper_name:ctx.meta.name
      ~name
      ~args
  | Tool_masc_local_runtime_dispatch ->
    Some
      (Keeper_tool_in_process_runtime.handle_masc_local_runtime_with_outcome
         ~config:ctx.config
         ~meta:ctx.meta
         ?continuation_channel:ctx.continuation_channel
         ?gate_context:ctx.gate_context
         ?gate_grant:ctx.gate_grant
         ~name
         ~args
         ())
  | Tool_read_image ->
    Some (Keeper_image_read.handle
      ?turn_sandbox_factory:ctx.turn_sandbox_factory
      ~config:ctx.config ~meta:ctx.meta ~args ())
  | Tool_analyze_image ->
    (* read-only vision sub-call; needs [net] (like masc_fusion), threaded from
       the turn-scoped dispatch context. The parent invocation identity rides
       along so candidate rows join this call (#35456). *)
    Some
      (Keeper_tool_in_process_runtime.handle_analyze_image_with_outcome
         ~config:ctx.config
         ?turn_sandbox_factory:ctx.turn_sandbox_factory
         ?tool_use_id:ctx.tool_use_id
         ?trace_id:ctx.trace_id
         ?sw:ctx.sw
         ?clock:ctx.clock
         ?net:ctx.net
         ~meta:ctx.meta
         ~args
         ())
  | Tool_music_render ->
    Some
      (Keeper_music_render.handle ~base_path:ctx.config.base_path
         ~keeper_name:ctx.meta.name ~args)
  | Tool_generate_image ->
    let active_runtime =
      Option.bind
        (Keeper_meta_contract.runtime_route_of_keeper_name ctx.meta.name)
        Runtime.get_runtime_by_id
    in
    Some
      (Keeper_generate_image.handle_with_outcome
         ~base_path:ctx.config.base_path
         ?active_runtime
         ?sw:ctx.sw
         ?clock:ctx.clock
         ?net:ctx.net
         ~meta:ctx.meta
         ~args
         ())
  | Tool_execute
  | Tool_search_files
  | Tool_read_file
  | Tool_edit_file
  | Tool_write_file
  | Tool_ide_annotate -> None
;;

let session_record_unwritten ~descriptor ~effect_disposition detail =
  let data =
    `Assoc
      [ "ok", `Bool false
      ; "error", `String "session_record_unwritten"
      ; "tool", `String descriptor.Keeper_tool_descriptor.internal_name
      ; "detail", `String detail
      ]
  in
  Keeper_tool_execution.failure_data
    ~class_:Tool_result.Runtime_failure
    ~effect_disposition
    ~message:(Yojson.Safe.to_string data)
    data
;;

(* [handle] hands itself to the shell-ir owner as a value: a masc stage
   found inside a shell line dispatches through the same routing as a
   direct call, without a forward reference or a module cycle. *)
(* The step after a call that returned: the writers its handler named go on
   the record before the result goes back ({!Keeper_tool_entry.after_call}). *)
let after_the_call (ctx : context) ~descriptor call_effect answered =
  Option.map
    (fun (execution : Keeper_tool_execution.t) ->
       match
         Keeper_tool_entry.after_call
           ~config:ctx.config
           ~meta:ctx.meta
           call_effect
           ~read_writers:execution.read_writers
       with
       | Ok () -> execution
       | Error detail ->
         (* A failed read keeps what it said of its effect. *)
         let effect_disposition =
           match execution.disposition with
           | Tool_result.Failed (_ : Tool_result.tool_failure_class) ->
             execution.failure_effect_disposition
           | Tool_result.Completed () | Tool_result.Deferred () ->
             Tool_result.Proven_post_effect
         in
         session_record_unwritten
           ~descriptor
           ~effect_disposition
           (Keeper_tool_entry.withheld detail))
    answered
;;

(* The writers of a call's result go on the session record before the result
   goes back ({!Keeper_tool_entry}): those known before the call, before it
   runs; those its handler names, after it ran. *)
let rec handle ?prepared_edit ?prepared_write ctx ~descriptor ~args =
  (* Choose the owner once for both the session record and Execute. A
     deferred command gets a new factory from the call's meta. A foreground
     guest uses the turn's frozen factory, including its network override. *)
  let defer =
    if descriptor.Keeper_tool_descriptor.runtime_handler = Tool_execute
       && Keeper_tool_execute_typed_input.requests_background args
    then
      Some (Keeper_execute_background.defer ?continuation_channel:ctx.continuation_channel
              ~config:ctx.config ~meta:ctx.meta ~args)
    else None
  in
  let sandbox =
    match defer, ctx.turn_sandbox_factory with
    | None, Some factory -> Keeper_sandbox_factory.execution_profile factory
    | None, None | Some _, _ -> Keeper_sandbox_runner.effective_sandbox_profile ~meta:ctx.meta
  in
  let call_effect = Keeper_tool_effect.of_call ~sandbox descriptor args
  in
  match Keeper_tool_entry.before_call ~config:ctx.config ~meta:ctx.meta call_effect with
  | Error detail ->
    Some
      (session_record_unwritten
         ~descriptor
         ~effect_disposition:Tool_result.Proven_pre_effect
         (Keeper_tool_entry.refusal detail))
  | Ok () ->
    let run () =
      match descriptor.Keeper_tool_descriptor.executor with
      | Filesystem -> handle_filesystem ?prepared_edit ?prepared_write ctx descriptor args
      | Shell_ir -> handle_shell_ir ctx ~dispatch:(handle ctx) ~defer descriptor args
      | In_process -> handle_in_process ctx descriptor args
    in
    (match run () with
     | answered -> after_the_call ctx ~descriptor call_effect answered
     | exception ((Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as stop) ->
       raise stop
     | exception failure ->
       let backtrace = Printexc.get_raw_backtrace () in
       (* The caller answers with the exception's text in place of a result,
          so a read that waited for its handler's writers records anyone's. *)
       (match
          Keeper_tool_entry.after_call
            ~config:ctx.config
            ~meta:ctx.meta
            call_effect
            ~read_writers:None
        with
        | Ok () -> Printexc.raise_with_backtrace failure backtrace
        | Error detail ->
          Some
            (session_record_unwritten
               ~descriptor
               ~effect_disposition:Tool_result.Effect_outcome_unknown
               (Keeper_tool_entry.withheld detail))))
;;
