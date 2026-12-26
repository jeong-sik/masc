module In_process = Keeper_tool_in_process_runtime

type tool =
  | Board
  | Keeper_task
  | Task
  | Plan
  | Run
  | Agent
  | Workspace_state
  | Misc
  | Agent_timeline
  | Schedule
  | Keepers
  | Wiki
  | Memory_write
  | Memory_retract
  | Constitution_write
  | Constitution_remove
  | Artifact_draft
  | Artifact_publish
  | Skill_publish
  | Skill_update
  | Check
  | Browser_tabs
  | Browser_read
  | Browser_session
  | Browser_goto
  | Browser_act
  | Browser_interact

type t =
  { tool : tool
  ; name : string
  ; id : string
  }

let name t = t.name
let id t = t.id

(* A question to a person is the asking turn's: it goes out through the chat
   writer that the turn holds. Its log takes appends from several processes
   ({!Keeper_ask_store}). *)
let misc_tool name =
  match Tool_schemas_misc.misc_operation_of_tool_name name with
  | Some (Misc_ask | Misc_ask_status | Misc_ask_withdraw) -> None
  | Some
      ( Misc_lane_declaration_read | Misc_lane_declaration_save | Misc_lane_attach
      | Misc_lane_observe | Misc_lane_detach | Misc_lane_act | Misc_lane_updates
      | Misc_lane_inspect | Misc_lane_slice | Misc_lane_action_status | Misc_lane_evidence
      | Misc_config | Misc_dashboard | Misc_gc | Misc_sandbox_volume_gc
      | Misc_keeper_waiting_inventory | Misc_tool_help | Misc_web_fetch | Misc_web_search
      | Misc_browser_tabs | Misc_browser_read | Misc_browser_session | Misc_browser_goto
      | Misc_browser_act | Misc_browser_interact | Misc_msx _ | Misc_candle_balance
      | Misc_candle_catalog | Misc_candle_purchase | Misc_candle_equip | Misc_candle_gift
      | Misc_dos_load | Misc_dos_meta | Misc_dos_inventory | Misc_dos_eject | Misc_dos_screen
      | Misc_dos_step | Misc_dos_press | Misc_dos_click | Misc_dos_type | Misc_dos_peek
      | Misc_dos_pass | Misc_dos_save | Misc_dos_delete | Misc_dos_restore | Misc_play_room
      | Misc_pull_requests )
  | None -> Some Misc
;;

let tool_of_handler ~name : Keeper_tool_descriptor.runtime_handler -> tool option = function
  | Tool_board_dispatch -> Some Board
  | Tool_task_dispatch -> Some Keeper_task
  | Tool_masc_task_dispatch -> Some Task
  | Tool_masc_plan_dispatch -> Some Plan
  | Tool_masc_run_dispatch -> Some Run
  | Tool_masc_agent_dispatch -> Some Agent
  | Tool_masc_workspace_dispatch -> Some Workspace_state
  | Tool_masc_misc_dispatch -> misc_tool name
  | Tool_masc_agent_timeline_dispatch -> Some Agent_timeline
  | Tool_masc_schedule_dispatch -> Some Schedule
  | Tool_masc_keeper_dispatch -> Some Keepers
  | Tool_masc_wiki_dispatch -> Some Wiki
  | Tool_memory_write -> Some Memory_write
  | Tool_memory_retract -> Some Memory_retract
  | Tool_constitution_write -> Some Constitution_write
  | Tool_constitution_remove -> Some Constitution_remove
  | Tool_artifact_draft -> Some Artifact_draft
  | Tool_artifact_publish -> Some Artifact_publish
  | Tool_skill_publish -> Some Skill_publish
  | Tool_skill_update -> Some Skill_update
  | Tool_keeper_check_dispatch -> Some Check
  | Tool_browser_tabs -> Some Browser_tabs
  | Tool_browser_read -> Some Browser_read
  | Tool_browser_session -> Some Browser_session
  | Tool_browser_goto -> Some Browser_goto
  | Tool_browser_act -> Some Browser_act
  | Tool_browser_interact -> Some Browser_interact
  | Tool_lane_addon _
  | Tool_execute
  | Tool_search_files
  | Tool_read_file
  | Tool_edit_file
  | Tool_write_file
  | Tool_ide_annotate
  | Tool_lane_status
  | Tool_tools_list
  | Tool_capability_search
  | Tool_context_status
  | Tool_peer_artifact
  | Tool_artifact_read
  | Tool_skill_validate
  | Tool_identity_link
  | Tool_identity_resource
  | Tool_identity_rest
  | Tool_workspace_memory_read
  | Tool_memory_search
  | Tool_memory_select
  | Tool_constitution_read
  | Tool_wiki_search
  | Tool_wiki_read
  | Tool_surface_read
  | Tool_surface_post
  | Tool_surface_react
  | Tool_surface_start_thread
  | Tool_surface_slack_session
  | Tool_voice_dispatch
  | Tool_web_search
  | Tool_web_fetch
  | Tool_keeper_fork_dispatch
  | Tool_keeper_code_query_dispatch
  | Tool_receipt_wait
  | Tool_masc_file_dispatch
  | Tool_analyze_image
  | Tool_read_image
  | Tool_generate_image
  | Tool_music_render -> None
;;

let of_descriptor (descriptor : Keeper_tool_descriptor.t) =
  let name = descriptor.internal_name in
  tool_of_handler ~name descriptor.runtime_handler
  |> Option.map (fun tool -> { tool; name; id = descriptor.id })
;;

let find id = Option.bind (Keeper_tool_descriptor.find_id id) of_descriptor


type call =
  { continuation_channel : Keeper_continuation_channel.t option
  ; turn_ref : Ids.Turn_ref.t option
  ; result_projection : Tool_output.model_projection
  ; gate_context : (unit -> Keeper_gate.causal_context) option
  ; gate_grant : Keeper_gate.cycle_grant option
  }

type resources =
  { sw : Eio.Switch.t option
  ; clock : float Eio.Time.clock_ty Eio.Resource.t option
  ; proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option
  ; publication_recovery_provider : Keeper_publication_recovery_availability.provider
  ; turn_sandbox_factory : Keeper_sandbox_factory.t option
  }

let passes_a_gate t =
  match t.tool with
  | Keepers -> true
  | Board | Keeper_task | Task | Plan | Run | Agent | Workspace_state | Misc | Agent_timeline
  | Schedule | Wiki | Memory_write | Memory_retract | Constitution_write | Constitution_remove
  | Artifact_draft | Artifact_publish | Skill_publish | Skill_update | Check | Browser_tabs
  | Browser_read | Browser_session | Browser_goto | Browser_act | Browser_interact -> false
;;

let run
      { sw; clock; proc_mgr; net; publication_recovery_provider; turn_sandbox_factory }
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      { continuation_channel
      ; turn_ref
      ; result_projection
      ; gate_context
      ; gate_grant
      }
      { tool; name; id = _ }
      ~args
  =
  let public_base () = Env_config_core.masc_http_base_url_opt () in
  match tool with
  | Board ->
    Keeper_tool_board_runtime.handle_board_tool_with_outcome ~meta ~turn_ref ~result_projection
      ~name ~args
  | Keeper_task ->
    Keeper_tool_task_runtime.handle_keeper_task_tool_with_outcome ~config ~meta ~name ~args
  | Task -> In_process.handle_masc_task_with_outcome ~config ~meta ~name ~args
  | Plan -> In_process.handle_masc_plan_with_outcome ~config ~meta ~name ~args
  | Run -> In_process.handle_masc_run_with_outcome ~config ~meta ~name ~args
  | Agent -> In_process.handle_masc_agent_with_outcome ~config ~meta ~name ~args
  | Workspace_state -> In_process.handle_masc_workspace_with_outcome ~config ~meta ~name ~args
  | Misc ->
    In_process.handle_masc_misc_with_outcome ~source_context:None ~continuation_channel
      ~release_post:(fun _ ~draft:_ -> Error "only a question to a person is posted")
      ?turn_ref ?gate_context ?gate_grant ~config ~meta ~name ~args ()
  | Agent_timeline ->
    In_process.handle_masc_agent_timeline_with_outcome ~config ~meta ~name ~args
  | Schedule ->
    In_process.handle_masc_schedule_with_outcome ~config ~meta ~result_projection
      ?continuation_channel ?turn_ref ~name ~args ()
  | Keepers ->
    In_process.handle_masc_keeper_with_outcome ~publication_recovery_provider ?sw ?clock
      ?proc_mgr ?net ?continuation_channel ?gate_context ?gate_grant ~config ~meta ~name ~args ()
  | Wiki ->
    Keeper_tool_registered_runtime.handle_registered_tool_with_outcome ~config
      ~keeper_name:meta.name ~name ~args
    |> Option.value
         ~default:
           (Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure
              ~effect_disposition:Tool_result.Proven_pre_effect
              (Printf.sprintf "no module of this server runs %s" name))
  | Memory_write -> In_process.handle_memory_write_with_outcome ~config ~meta ~args
  | Memory_retract -> In_process.handle_memory_retract_with_outcome ~config ~meta ~args
  | Constitution_write -> In_process.handle_constitution_write_with_outcome ~config ~meta ~args
  | Constitution_remove -> In_process.handle_constitution_remove_with_outcome ~config ~meta ~args
  | Artifact_draft ->
    Keeper_artifact_draft.handle ~base_path:config.base_path ~public_base:(public_base ())
      ~keeper:meta.name ~args ()
  | Artifact_publish ->
    Keeper_artifact_publish.handle ~base_path:config.base_path ~public_base:(public_base ())
      ~author:meta.name ~args
  | Skill_publish ->
    Keeper_skill_publish.handle ~capability_surface:None
      ~descriptors:(Keeper_tool_descriptor.all_descriptors ()) ~config ~keeper_name:meta.name
      ~args
  | Skill_update ->
    Keeper_skill_update.handle ~capability_surface:None
      ~descriptors:(Keeper_tool_descriptor.all_descriptors ()) ~config ~keeper_name:meta.name
      ~args
  | Check -> Keeper_check_run_tool.handle ~config ~meta ~continuation_channel ~name ~args
  | Browser_tabs -> In_process.handle_browser_tabs_with_outcome ~config ~meta ~args
  | Browser_read -> In_process.handle_browser_read_with_outcome ~config ~meta ~args
  | Browser_session -> In_process.handle_browser_session_with_outcome ~config ~meta ~args
  | Browser_goto -> In_process.handle_browser_goto_with_outcome ~config ~meta ~args
  | Browser_act ->
    In_process.handle_browser_act_with_outcome ~turn_sandbox_factory ~config ~meta ~args
  | Browser_interact -> In_process.handle_browser_interact_with_outcome ~config ~meta ~args
;;

type ask =
  invocation:Agent_core.Tool_contract.Invocation.t option ->
  call ->
  t ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t

let the_server : (Agent_core.Tool.recorder * ask) option Atomic.t = Atomic.make None
let ask_the_server recorder ask = Atomic.set the_server (Some (recorder, ask))

let recorder descriptor =
  Option.bind (of_descriptor descriptor) (fun (_ : t) -> Option.map fst (Atomic.get the_server))
;;

let handle ~invocation resources ~config ~meta call t ~args =
  match Atomic.get the_server with
  | Some (_, ask) -> ask ~invocation call t ~args
  | None -> run resources ~config ~meta call t ~args
;;
