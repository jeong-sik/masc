module Start = Keeper_direct_turn_start
module Message_scope = Keeper_world_observation_message_scope

let recent_conversation ~config ~meta ~goes_on direct_message =
  let from_connector =
    String.trim (Keeper_invocation_contract.direct_message_channel direct_message) <> ""
  in
  if from_connector || not (Keeper_invocation_contract.direct_message_direct_reply direct_message)
  then []
  else
    Message_scope.collect_recent_direct_conversation
      ?current_input:(if goes_on then None else Some direct_message)
      ~config ~meta ()
;;

type t =
  { turn_group : Keeper_declared_instructions.turn_group
  ; skill_snapshot : Skill_catalog_snapshot.t
  ; tool_authority : Keeper_turn_tool_authority.t
  ; world_observation : Keeper_world_observation.world_observation
  ; write : unit -> Keeper_agent_run.turn_prompt
  }

let telemetry_feedback ~(config : Workspace.config) (meta : Keeper_meta_contract.keeper_meta) =
  let unavailable detail =
    Log.Keeper.warn ~keeper_name:meta.name "telemetry feedback unavailable: %s" detail;
    ""
  in
  match meta.telemetry_feedback_enabled with
  | None | Some false -> ""
  | Some true ->
    let window_hours =
      match meta.telemetry_feedback_window_hours with
      | Some hours when hours > 0 ->
        min hours Keeper_types_profile.max_telemetry_feedback_window_hours
      | Some _ | None -> Keeper_types_profile.default_telemetry_feedback_window_hours
    in
    Cancel_safe.protect
      ~on_exn:(fun exn -> unavailable (Printexc.to_string exn))
      (fun () ->
         match
           Model_inference_metrics.compute ~base_path:config.base_path
             ~window_minutes:(window_hours * 60)
         with
         | Ok aggregate -> Model_inference_metrics.render_keeper_prompt_feedback aggregate
         | Error error -> unavailable (Model_inference_metrics.read_error_to_string error))
;;

(* The history of a request that goes on already holds what was recalled for
   it, and a batch has no single sender to recall. *)
let connector_memory ~(config : Workspace.config) ~reply_route (start : Start.t) =
  let { Start.meta; operation; source; resume; _ } = start in
  match reply_route, operation.batch_membership, source.external_message_id, operation.input with
  | Some route, None, Some _, Some input when not (Keeper_turn_resume.goes_on resume) ->
    let base_path = config.base_path in
    Domain_pool_ref.submit_io_or_inline ~name:"direct_connector_memory_recall" (fun () ->
      Cancel_safe.protect
        ~on_exn:(fun _ -> Error "recent connector evidence unavailable")
        (fun () ->
           let open Result.Syntax in
           let* input = Keeper_chat_operation_payload.input_of_json input in
           let* scoped =
             Keeper_connector_memory_recall.select_direct_operation ~base_path ~keeper_id:meta.name
               ~route ~source ~message:input.message
           in
           match scoped with
           | None -> Ok None
           | Some request ->
             Keeper_connector_memory_recall.render_for_workspace ~base_path ~keeper_id:meta.name
               request))
  | _ -> Ok None
;;

let with_connector_memory ~config ~reply_route (start : Start.t) access context =
  if Keeper_request_tool_access.supports_request_only_context access
     && Env_config_keeper.KeeperMemoryOs.recall_enabled ()
  then (
    match connector_memory ~config ~reply_route start with
    | Ok (Some text) ->
      Keeper_context_layers.append_unattributed context Connector_personal_memory text
    | Ok None -> context
    | Error _ ->
      Log.Keeper.warn ~keeper_name:start.meta.name "Scoped connector memory read was unavailable";
      context)
  else context
;;

let observe
      ~(config : Workspace.config)
      ~preview
      ~input_source
      ~turn_instructions
      ~recent_conversation
      ~reply_route
      (start : Start.t)
  =
  let meta = start.meta and turn_ref = start.turn_ref in
  let current_task, skill_snapshot =
    Keeper_turn_preview.with_preparation ~writer:(Some preview) ~turn_ref:(Some turn_ref)
      ~phase:Keeper_turn_preview.Task_preparation
      (fun () ->
         let current_task = Keeper_world_observation_inputs.read_current_task ~config ~meta in
         current_task, Keeper_agent_run.capture_skill_snapshot ~base_path:config.base_path)
  in
  let tool_authority =
    Keeper_turn_preview.with_preparation ~writer:(Some preview) ~turn_ref:(Some turn_ref)
      ~phase:Keeper_turn_preview.Skill_preparation
      (fun () -> Keeper_turn_tool_authority.capture ~config ~keeper_name:meta.name)
  in
  let turn_group =
    Keeper_declared_instructions.for_turn ~base_path:config.base_path start.profile_defaults
  in
  let active_goal_summaries =
    Keeper_unified_prompt.active_goal_summaries ~config ~keeper_name:meta.name
  in
  (* The prompt and the receipt read this one observation of the approvals. *)
  let world_observation =
    Keeper_world_observation.observe_direct_keeper_msg ~config ~meta
      ~active_goals:(Result.map Keeper_unified_prompt.active_work_goal_ids active_goal_summaries)
  in
  let { Keeper_turn_shared_inputs.lane_updates; workspace_memory; wiki_contents; shared_storage } =
    Keeper_turn_shared_inputs.observe ~preview ~config ~keeper_name:meta.name
      ?keeper_uid:meta.keeper_id ()
  in
  let write () : Keeper_agent_run.turn_prompt =
    let context =
      Keeper_direct_turn_context.prepare ~direct_input_source:(Some input_source)
        ~group_goals:(Keeper_declared_instructions.goal_ids turn_group)
        ~active_goal_summaries ~current_task ~workspace_memory ~wiki_contents ~shared_storage
        ~lane_updates
        ~approval_authority_text:
          (Keeper_unified_prompt.format_approval_authority_observation
             world_observation.approval_authority)
        ~recent_direct_conversation_text:
          (Message_scope.render_recent_direct_conversation_context recent_conversation)
        ~telemetry_feedback_text:(telemetry_feedback ~config meta)
        ~turn_instructions_text:
          (match turn_instructions with
           | None -> ""
           | Some instructions -> "--- Turn-specific instructions ---\n" ^ instructions)
        ()
    in
    { dynamic_context = Keeper_direct_turn_context.project context ~workspace_memory_access:None
    ; dynamic_context_for_tools =
        Some
          (fun access ->
             Keeper_direct_turn_context.project_partition context
               ~workspace_memory_access:(Some access)
             |> with_connector_memory ~config ~reply_route start access)
    }
  in
  { turn_group; skill_snapshot; tool_authority; world_observation; write }
;;
