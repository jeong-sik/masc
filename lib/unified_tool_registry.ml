(** Unified Tool Registry Ratchet — P0-1.

    Single registration flow over the raw MCP schema inventory and the
    descriptor-owned Keeper handler inventory.

    The flow registers a dispatch tag (+ schema) for every name that does not
    already have one, then enforces the startup invariant that every
    LLM-visible schema resolves to a tag.

    Design notes:
    - We never overwrite an existing tag. Modules that already register via
      [Tool_spec] keep their precise tag; this ratchet only fills the gaps.
    - [Mod_keeper_task] is introduced as the canonical tag for the closed
      keeper task-operation cluster. Real execution still flows through the
      keeper internal runtime, but the tag makes the cluster first-class in
      the unified registry.
    - Descriptor handlers derive their tag from the typed runtime handler. *)

module TD = Tool_dispatch

(** Closed set of keeper task-operation names handled by
    [Keeper_tool_task_runtime.handle_keeper_task_tool]. Derived from
    [Keeper_tooling.Name] so the registry and the typed handler cluster stay
    in sync. *)
let keeper_task_tool_names =
  List.map
    Keeper_tooling.Name.to_string
    Keeper_tooling.Name.
      [ Tasks_list
      ; Tasks_audit
      ; Broadcast
      ; Task_create
      ; Task_claim
      ; Task_done
      ]

let is_keeper_task_tool_name name = List.mem name keeper_task_tool_names

(** Workspace state tools are handled by [Tool_workspace] dispatch and share
    [Mod_state] even when the module-load [Tool_spec] side effect has not run
    yet. The workspace schema inventory owns this dispatch cluster. *)
let workspace_state_tool_names =
  List.map (fun (s : Masc_domain.tool_schema) -> s.name) Tools.workspace_schemas

let is_workspace_state_tool_name name = List.mem name workspace_state_tool_names

let inline_runtime_tool_names =
  List.map
    Tool_schemas_misc.mcp_runtime_tool_name
    Tool_schemas_misc.mcp_runtime_operations
;;

let is_inline_runtime_tool_name name = List.mem name inline_runtime_tool_names

let control_tool_names =
  List.map
    (fun (schema : Masc_domain.tool_schema) -> schema.name)
    Tool_schemas_misc.control_schemas
;;

let is_control_tool_name name = List.mem name control_tool_names

(** Exact dispatch tag for one typed descriptor handler. *)
let tag_of_runtime_handler
      (handler : Keeper_tool_descriptor.runtime_handler)
  : TD.module_tag
  =
  let open TD in
  let open Keeper_tool_descriptor in
  match handler with
  | Tool_masc_plan_dispatch -> Mod_plan
  | Tool_masc_run_dispatch -> Mod_run
  | Tool_masc_agent_dispatch -> Mod_agent
  | Tool_masc_task_dispatch -> Mod_task
  | Tool_masc_workspace_dispatch -> Mod_state
  | Tool_masc_agent_timeline_dispatch -> Mod_agent_timeline
  | Tool_masc_schedule_dispatch -> Mod_schedule
  | Tool_keeper_code_query_dispatch -> Mod_code_query
  | Tool_masc_misc_dispatch
  | Tool_web_search
  | Tool_web_fetch
  | Tool_browser_tabs
  | Tool_browser_read
  | Tool_browser_session
  | Tool_browser_goto | Tool_browser_act | Tool_browser_interact -> Mod_misc
  | Tool_masc_local_runtime_dispatch -> Mod_local_runtime
  | Tool_masc_wiki_dispatch -> Mod_wiki
  | Tool_board_dispatch -> Mod_inline
  | Tool_task_dispatch -> Mod_keeper_task
  | Tool_execute
  | Tool_search_files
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
  | Tool_receipt_wait
  | Tool_ide_annotate
  | Tool_voice_dispatch
  | Tool_masc_keeper_dispatch
  | Tool_masc_fusion_dispatch
  | Tool_masc_fusion_status
  | Tool_masc_fusion_decision
  | Tool_masc_file_dispatch
  | Tool_keeper_fork_dispatch
  | Tool_keeper_check_dispatch
  | Tool_keeper_job_dispatch
  | Tool_lane_addon _
  | Tool_analyze_image | Tool_read_image | Tool_generate_image | Tool_music_render -> Mod_external

(** Resolve only exact schema or descriptor membership. *)
let tag_of_name name : TD.module_tag option =
  if is_workspace_state_tool_name name then Some TD.Mod_state
  else if is_keeper_task_tool_name name then Some TD.Mod_keeper_task
  else if is_inline_runtime_tool_name name then Some TD.Mod_inline
  else if is_control_tool_name name then Some TD.Mod_control
  else
    match Keeper_tool_descriptor.descriptors_for_internal name with
    | [ descriptor ] -> Some (tag_of_runtime_handler descriptor.runtime_handler)
    | [] ->
      (match Keeper_tool_descriptor.find_public name with
       | Some descriptor -> Some (tag_of_runtime_handler descriptor.runtime_handler)
       | None -> None)
    | _ :: _ :: _ -> invalid_arg ("duplicate tool descriptors for " ^ name)

(** Register the canonical schema while preserving an existing precise tag. *)
let register_canonical_schema (schema : Masc_domain.tool_schema) default_tag =
  let tag =
    match TD.lookup_tag schema.name with
    | Some registered_tag -> registered_tag
    | None -> default_tag
  in
  TD.register_module_tag ~schemas:[ schema ] ~tag

(** 1. Register every LLM-visible schema from [Config.raw_all_tool_schemas]
    that does not already have a tag. *)
let register_visible_raw_schemas () =
  Config.raw_all_tool_schemas
  |> List.iter (fun (schema : Masc_domain.tool_schema) ->
       if Tool_catalog.is_visible schema.name
       then
         match tag_of_name schema.name with
         | Some tag -> register_canonical_schema schema tag
         | None ->
           invalid_arg
             ("visible tool schema has no exact dispatch owner: " ^ schema.name))

(** Resolve a descriptor's validation schema from its runtime owner through
    the raw runtime inventory. *)
let runtime_schema_for_descriptor
      (descriptor : Keeper_tool_descriptor.t)
  : Masc_domain.tool_schema option
  =
  let inventory =
    match descriptor.runtime_handler with
    | Keeper_tool_descriptor.Tool_execute | Keeper_tool_descriptor.Tool_search_files
    | Keeper_tool_descriptor.Tool_read_file | Keeper_tool_descriptor.Tool_edit_file
    | Keeper_tool_descriptor.Tool_write_file | Keeper_tool_descriptor.Tool_lane_status
    | Keeper_tool_descriptor.Tool_tools_list | Keeper_tool_descriptor.Tool_capability_search
    | Keeper_tool_descriptor.Tool_context_status | Keeper_tool_descriptor.Tool_peer_artifact
    | Keeper_tool_descriptor.Tool_artifact_read | Keeper_tool_descriptor.Tool_skill_validate
    | Keeper_tool_descriptor.Tool_identity_link
    | Keeper_tool_descriptor.Tool_identity_resource
    | Keeper_tool_descriptor.Tool_artifact_draft | Keeper_tool_descriptor.Tool_artifact_publish | Keeper_tool_descriptor.Tool_skill_publish
    | Keeper_tool_descriptor.Tool_skill_update
    | Keeper_tool_descriptor.Tool_workspace_memory_read
    | Keeper_tool_descriptor.Tool_memory_search | Keeper_tool_descriptor.Tool_memory_select
    | Keeper_tool_descriptor.Tool_memory_retract | Keeper_tool_descriptor.Tool_memory_write
    | Keeper_tool_descriptor.Tool_constitution_write | Keeper_tool_descriptor.Tool_constitution_read
    | Keeper_tool_descriptor.Tool_constitution_remove | Keeper_tool_descriptor.Tool_wiki_search
    | Keeper_tool_descriptor.Tool_wiki_read | Keeper_tool_descriptor.Tool_surface_read
    | Keeper_tool_descriptor.Tool_surface_post
    | Keeper_tool_descriptor.Tool_surface_react
    | Keeper_tool_descriptor.Tool_surface_start_thread
    | Keeper_tool_descriptor.Tool_surface_slack_session
    | Keeper_tool_descriptor.Tool_ide_annotate | Keeper_tool_descriptor.Tool_voice_dispatch
    | Keeper_tool_descriptor.Tool_task_dispatch | Keeper_tool_descriptor.Tool_board_dispatch
    | Keeper_tool_descriptor.Tool_masc_task_dispatch
    | Keeper_tool_descriptor.Tool_masc_plan_dispatch | Keeper_tool_descriptor.Tool_masc_run_dispatch
    | Keeper_tool_descriptor.Tool_masc_agent_dispatch
    | Keeper_tool_descriptor.Tool_masc_workspace_dispatch
    | Keeper_tool_descriptor.Tool_masc_misc_dispatch | Keeper_tool_descriptor.Tool_web_search
    | Keeper_tool_descriptor.Tool_web_fetch | Keeper_tool_descriptor.Tool_browser_tabs
    | Keeper_tool_descriptor.Tool_browser_read | Keeper_tool_descriptor.Tool_browser_session
    | Keeper_tool_descriptor.Tool_browser_goto | Keeper_tool_descriptor.Tool_browser_act
    | Keeper_tool_descriptor.Tool_browser_interact
    | Keeper_tool_descriptor.Tool_masc_agent_timeline_dispatch
    | Keeper_tool_descriptor.Tool_masc_schedule_dispatch
    | Keeper_tool_descriptor.Tool_keeper_code_query_dispatch
    | Keeper_tool_descriptor.Tool_receipt_wait
    | Keeper_tool_descriptor.Tool_keeper_fork_dispatch
    | Keeper_tool_descriptor.Tool_keeper_check_dispatch
    | Keeper_tool_descriptor.Tool_keeper_job_dispatch
    | Keeper_tool_descriptor.Tool_masc_keeper_dispatch
    | Keeper_tool_descriptor.Tool_masc_fusion_dispatch
    | Keeper_tool_descriptor.Tool_masc_fusion_status
    | Keeper_tool_descriptor.Tool_masc_fusion_decision
    | Keeper_tool_descriptor.Tool_masc_file_dispatch
    | Keeper_tool_descriptor.Tool_masc_wiki_dispatch
    | Keeper_tool_descriptor.Tool_masc_local_runtime_dispatch
    | Keeper_tool_descriptor.Tool_analyze_image | Keeper_tool_descriptor.Tool_read_image | Keeper_tool_descriptor.Tool_generate_image
    | Keeper_tool_descriptor.Tool_music_render
    | Keeper_tool_descriptor.Tool_lane_addon _ -> Config.raw_all_tool_schemas
  in
  List.find_opt
    (fun (schema : Masc_domain.tool_schema) ->
       String.equal schema.name descriptor.internal_name)
    inventory
;;

(** 2. Register each descriptor's internal handler name with its exact runtime
    schema. Descriptor schemas remain the model-facing, pre-translation
    contract. *)
let register_descriptor_handlers () =
  Keeper_tool_descriptor.all_descriptors ()
  |> List.iter (fun (descriptor : Keeper_tool_descriptor.t) ->
         let schema =
           match runtime_schema_for_descriptor descriptor with
           | Some schema -> schema
           | None ->
             invalid_arg
               ("descriptor internal handler has no exact runtime schema: "
                ^ descriptor.internal_name)
         in
         register_canonical_schema
           schema
           (tag_of_runtime_handler descriptor.runtime_handler))

(** Run the complete unified registration flow. Safe to call multiple times
    (subsequent calls are no-ops for already-registered names). *)
let register_all () =
  register_visible_raw_schemas ();
  register_descriptor_handlers ()

(** Names of LLM-visible schemas that still lack a dispatch tag. Empty when
    the ratchet is complete. *)
let visible_schemas_missing_tags () =
  Config.visible_tool_schemas ()
  |> List.filter (fun (s : Masc_domain.tool_schema) ->
       Option.is_none (TD.lookup_tag s.name))
  |> List.map (fun (s : Masc_domain.tool_schema) -> s.name)

(** Startup invariant: every LLM-visible schema has a dispatch tag.
    Raises [Failure] if the invariant is violated so boot cannot proceed
    with a half-registered surface. *)
let enforce_visible_tag_coverage () =
  match visible_schemas_missing_tags () with
  | [] -> ()
  | missing ->
    let msg =
      Printf.sprintf
        "P0-1 invariant violation: %d LLM-visible schema(s) lack a dispatch tag: %s"
        (List.length missing)
        (String.concat ", " missing)
    in
    Log.Server.error "%s" msg;
    failwith msg

(** Every tool name an Add-on export must not take: the schema names of
    [Config.raw_all_tool_schemas] and every name a Keeper descriptor
    registers. *)
let reserved_tool_names () =
  List.map (fun (schema : Masc_domain.tool_schema) -> schema.name) Config.raw_all_tool_schemas
  @ (Keeper_tool_descriptor.all_descriptors ()
     |> List.concat_map Keeper_tool_descriptor.registered_names)
  |> List.sort_uniq String.compare
