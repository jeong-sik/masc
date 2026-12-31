module L = Outside_text_laws
module Kname = Keeper_tool_name
module Kteam = Keeper_tooling.Name
module Misc = Tool_schemas_misc
module Browser = Browser_lane.Action

type 'a known =
  | Before_call of 'a
  | At_handler

type t =
  | Known of
      { effect_kind : L.effect_kind known
      ; writers : Outside_text_writer.identity list known
      }
  | Unresolved

let known effect_kind writers = Known { effect_kind = Before_call effect_kind; writers }

let kind = function
  | Known { effect_kind = Before_call kind; writers = (_ : Outside_text_writer.identity list known) } ->
    kind
  | Known { effect_kind = At_handler; writers = (_ : Outside_text_writer.identity list known) }
  | Unresolved ->
    L.tool_effect L.Unresolved
;;

(* Whose text a result brings in, when the call alone tells. [unknown] is a
   row someone else wrote that keeps no record of its writer's session: a
   Board post, a Task, a memory, a wiki page (§3.5). *)
let nothing = Before_call []
let unknown = Before_call [ L.Unknown_writer ]

let runs_command = L.Runs_code
let queries_code = L.Runs_code

let asks_language_server input =
  match Json_util.assoc_member_opt "question" input with
  | None | Some `Null -> false
  | Some _ -> true
;;

let code_query input = if asks_language_server input then queries_code else L.Within
let writes_file = L.Persists
let starts_thread = L.Posts_elsewhere
let reads_image = L.Within

let of_name parse classify name =
  match parse name with
  | Some vocabulary -> classify vocabulary
  | None -> Unresolved
;;

let of_input parse classify input =
  match parse input with
  | Ok value -> classify value
  | Error _ -> Unresolved
;;

let keeper =
  of_name Kname.of_string (function
    | Kname.Keeper_list | Kname.Keeper_delegate_targets -> known L.Within nothing
    (* A delegation's status carries the other Keeper's answer. *)
    | Kname.Keeper_status | Kname.Keeper_audit
    | Kname.Keeper_delegate_status | Kname.Keeper_delegate_status_many ->
      known L.Within unknown
    | Kname.Keeper_delegate | Kname.Keeper_delegate_cancel | Kname.Keeper_msg
    | Kname.Keeper_up | Kname.Keeper_down ->
      known L.Hands_off nothing
    | Kname.Keeper_clear | Kname.Keeper_reset | Kname.Keeper_runtime_assign ->
      known L.Persists nothing
    | Kname.Keeper_sandbox_start | Kname.Keeper_sandbox_stop -> known L.Runs_code nothing)
;;

let task =
  of_name Kteam.of_string (function
    | Kteam.Tasks_list -> known L.Within unknown
    | Kteam.Broadcast | Kteam.Task_create -> known L.Hands_off nothing
    (* The result is the Task's row, whoever wrote it: a claim of the next
       Task takes one someone else made. *)
    | Kteam.Task_claim | Kteam.Task_done | Kteam.Task_cancel | Kteam.Task_release ->
      known L.Hands_off unknown)
;;

let masc_task =
  of_name Tool_name.Task_name.of_string (function
    | Tool_name.Task_name.Tasks | Tool_name.Task_name.Task_history -> known L.Within unknown
    | Tool_name.Task_name.Add_task | Tool_name.Task_name.Batch_add_tasks ->
      known L.Hands_off nothing
    | Tool_name.Task_name.Transition | Tool_name.Task_name.Update_priority
    | Tool_name.Task_name.Task_set_goal ->
      known L.Hands_off unknown)
;;

let board =
  of_name Tool_name.Board_name.of_string (function
    | Tool_name.Board_name.Board_stats -> known L.Within nothing
    | Tool_name.Board_name.Board_list | Tool_name.Board_name.Board_post_get
    | Tool_name.Board_name.Board_search
    | Tool_name.Board_name.Board_hearths
    | Tool_name.Board_name.Board_sub_board_list | Tool_name.Board_name.Board_sub_board_get ->
      known L.Within unknown
    (* Writing the Keeper's own post or sub-board. *)
    | Tool_name.Board_name.Board_post | Tool_name.Board_name.Board_post_update
    | Tool_name.Board_name.Board_sub_board_create
    | Tool_name.Board_name.Board_sub_board_update ->
      known L.Hands_off nothing
    (* Acting on a post or thread that others wrote in. *)
    | Tool_name.Board_name.Board_comment | Tool_name.Board_name.Board_vote
    | Tool_name.Board_name.Board_comment_vote | Tool_name.Board_name.Board_reaction
    | Tool_name.Board_name.Board_delete
    | Tool_name.Board_name.Board_cleanup | Tool_name.Board_name.Board_close
    | Tool_name.Board_name.Board_reopen | Tool_name.Board_name.Board_sub_board_delete ->
      known L.Hands_off unknown)
;;

let goal =
  of_name Tool_name.Goal_name.of_string (function
    | Tool_name.Goal_name.Goal_list -> known L.Within unknown
    | Tool_name.Goal_name.Goal_upsert | Tool_name.Goal_name.Goal_measure
    | Tool_name.Goal_name.Goal_transition ->
      known L.Persists nothing)
;;

let workspace name =
  match Tool_schemas_workspace_core.operation_of_tool_name name with
  (* The room's status lists its Tasks and messages. *)
  | Some Tool_schemas_workspace_core.Status -> known L.Within unknown
  | Some Tool_schemas_workspace_core.Check -> known L.Within nothing
  | Some Tool_schemas_workspace_core.Heartbeat -> known L.Persists nothing
  | None -> goal name
;;

let file =
  of_name Tool_name.File_name.of_string (function
    | Tool_name.File_name.File_list -> known L.Within unknown)
;;

let plan =
  of_name Misc.plan_operation_of_tool_name (function
    | Misc.Plan_get_task -> known L.Within unknown
    | Misc.Plan_set_task | Misc.Plan_clear_task -> known L.Persists nothing)
;;

let run =
  of_name Tool_schemas_run.operation_of_tool_name (function
    | Tool_schemas_run.Run_list -> known L.Within unknown
    (* A get makes the run's files when they are missing. *)
    | Tool_schemas_run.Run_get -> known L.Persists unknown
    | Tool_schemas_run.Run_init | Tool_schemas_run.Run_plan -> known L.Persists nothing)
;;

let agent =
  of_name Tool_schemas_agent.operation_of_tool_name (function
    | Tool_schemas_agent.Agent_card | Tool_schemas_agent.Get_metrics ->
      known L.Within nothing)
;;

let agent_timeline =
  of_name Tool_schemas_agent_timeline.operation_of_tool_name (function
    | Tool_schemas_agent_timeline.Agent_timeline -> known L.Within unknown)
;;

let schedule =
  of_name Tool_schemas_schedule.find_definition (fun definition ->
    match definition.Tool_schemas_schedule.action with
    | Tool_schemas_schedule.List_requests | Tool_schemas_schedule.Get_request
    | Tool_schemas_schedule.List_notes ->
      known L.Within unknown
    | Tool_schemas_schedule.Create_request | Tool_schemas_schedule.Update_request
    | Tool_schemas_schedule.Cancel_request | Tool_schemas_schedule.Add_note ->
      known L.Persists nothing
    | Tool_schemas_schedule.Create_lane_act_request
    | Tool_schemas_schedule.Update_lane_act_request ->
      known L.Writes_outside nothing)
;;

let fork =
  of_name Tool_schemas_fork.find_definition (fun definition ->
    match definition.Tool_schemas_fork.action with
    | Tool_schemas_fork.Start | Tool_schemas_fork.Cancel -> known L.Hands_off nothing
    (* A fork's status can carry what the fork wrote. *)
    | Tool_schemas_fork.Status -> known L.Within unknown)
;;

let check =
  of_name Tool_schemas_check_run.find_definition (fun definition ->
    match definition.Tool_schemas_check_run.action with
    | Tool_schemas_check_run.Start | Tool_schemas_check_run.Cancel ->
      known L.Runs_code nothing
    (* A check runs on its group's box, whose network this call does not know. *)
    | Tool_schemas_check_run.Status -> known L.Within unknown)
;;

let wiki =
  of_name Tool_wiki.find_operation (function
    | Tool_schemas_wiki.List_pages | Tool_schemas_wiki.Read_page
    | Tool_schemas_wiki.Search_pages | Tool_schemas_wiki.Lint_pages ->
      known L.Within unknown
    | Tool_schemas_wiki.Create_page | Tool_schemas_wiki.Update_page -> known L.Persists nothing)
;;

let voice =
  of_name Keeper_tool_voice_runtime.command_of_string (function
    | Keeper_tool_voice_runtime.Speak -> known L.Posts_elsewhere nothing
    (* Sends the text to the TTS account and keeps the clip as an attachment,
       as keeper_generate_image keeps its pictures; sending it is a post. *)
    | Keeper_tool_voice_runtime.Clip -> known L.Persists nothing
    (* Records the host's microphone and sends it to a speech-to-text account:
       whoever spoke near it. *)
    | Keeper_tool_voice_runtime.Listen -> known L.Writes_outside unknown
    | Keeper_tool_voice_runtime.Agent -> known L.Within nothing)
;;

let image_read ~file_writers input =
  match Keeper_image_source.sandbox_path input with
  | Some path -> known reads_image (file_writers ~path:(String.trim path) ~cwd:None)
  | None -> known reads_image unknown
;;

let web_search = known L.Sends_to_network At_handler
let web_fetch = known L.Sends_to_network At_handler
(* A read that names no browser first opens the Keeper's own Space when it is
   not open. The Space is empty: no page loads and nothing is sent out. *)
let browser_read = known L.Within At_handler
let browser_goto = known L.Sends_to_network At_handler
let browser_interact = known L.Writes_outside At_handler

let browser_control = function
  | Browser.Space_status | Browser.List_spaces
  | Browser.Wait_for_control (_ : Browser.control_wait) ->
    known L.Within At_handler
  (* Who drives the operator's browser changes, or the Space closes the pages
     it does not keep. *)
  | Browser.Hand_off | Browser.Take_over
  | Browser.Adopt_tab { tab_id = (_ : int); expected_url = (_ : string) }
  | Browser.Release_tab (_ : int)
  | Browser.Finish_space (_ : Browser.keep_pages) ->
    known L.Writes_outside At_handler
;;

let browser_interaction = function
  | Browser.Upload { target = (_ : Browser.upload_target); paths = (_ : string list) }
  | Browser.Back | Browser.Forward | Browser.Reload ->
    known L.Sends_to_network At_handler
  | Browser.Stop_loading -> known L.Within At_handler
  | Browser.Set_cookie (_ : Browser.cookie) | Browser.Delete_cookie (_ : string)
  | Browser.Set_emulation (_ : Browser.emulation) | Browser.Clear_emulation
  | Browser.Block_requests (_ : string list) | Browser.Unblock_requests
  | Browser.Accept_dialog (_ : string option) | Browser.Dismiss_dialog | Browser.Close_tab ->
    known L.Writes_outside At_handler
;;

let browser_act =
  of_input Browser.parse (function
    | Browser.Open_tab { url = (_ : string); reach = (_ : Browser.reach) } -> known L.Sends_to_network At_handler
    | Browser.Control control -> browser_control control
    | Browser.On_tab { tab_id = (_ : int); interaction } -> browser_interaction interaction)
;;

let lane_updates =
  of_input Lane_addon_subscription.operation_of_args (function
    | Lane_addon_subscription.Inspect -> known L.Within nothing
    (* The handler names the output the update came from. *)
    | Lane_addon_subscription.Read -> known L.Within At_handler
    | Lane_addon_subscription.Save | Lane_addon_subscription.Acknowledge ->
      known L.Persists nothing)
;;

let play_room =
  (* Every action answers with the room's history, which its players write. *)
  of_input Play_room.parse_action (fun action ->
    match (Play_room.operation action : Play_room.operation) with
    | Play_room.Join | Play_room.Leave -> known L.Persists unknown
    | Play_room.Read (_ : int option) -> known L.Within unknown
    | Play_room.Say { message_id = (_ : string); text = (_ : string) } ->
      known L.Posts_elsewhere unknown)
;;

(* An Add-on that declares no effect for an action is [Writes_outside]
   (§3.8). Its text is [Unknown] here, because this name does not say which
   installation answers. The tool an Add-on exports does. *)
let msx = function
  | Msx_tool.Load | Msx_tool.Eject | Msx_tool.Change_disk | Msx_tool.Press
  | Msx_tool.Step | Msx_tool.Step_until_change | Msx_tool.Restore ->
    known L.Writes_outside unknown
  | Msx_tool.Save | Msx_tool.Delete | Msx_tool.Export_disk -> known L.Persists nothing
  | Msx_tool.Screen | Msx_tool.Meta | Msx_tool.Checkpoint_info | Msx_tool.Peek
  | Msx_tool.Ram_diff ->
    known L.Within unknown
;;

let misc (descriptor : Keeper_tool_descriptor.t) input =
  of_name Misc.misc_operation_of_tool_name (function
    | Misc.Misc_config | Misc.Misc_tool_help | Misc.Misc_candle_balance
    | Misc.Misc_candle_catalog ->
      known L.Within nothing
    (* A declaration is a row a Keeper saved, with no record of its session. *)
    | Misc.Misc_lane_declaration_read
    | Misc.Misc_ask_status | Misc.Misc_dashboard | Misc.Misc_keeper_waiting_inventory
    | Misc.Misc_pull_requests ->
      known L.Within unknown
    (* The handler names the installations whose rows or receipts it read. *)
    | Misc.Misc_lane_inspect | Misc.Misc_lane_slice | Misc.Misc_lane_action_status ->
      known L.Within At_handler
    | Misc.Misc_lane_declaration_save
    | Misc.Misc_ask_withdraw | Misc.Misc_gc | Misc.Misc_candle_purchase
    | Misc.Misc_candle_equip | Misc.Misc_dos_save | Misc.Misc_dos_delete ->
      known L.Persists nothing
    | Misc.Misc_lane_updates -> lane_updates input
    | Misc.Misc_lane_evidence ->
      (match Keeper_tool_descriptor.readonly_for_input descriptor ~input with
       (* A webhook's body. The handler names the output it arrived at. *)
       | Some true -> known L.Within At_handler
       (* Evidence can be delivered to other Keepers. *)
       | Some false | None -> known L.Hands_off nothing)
    (* Observing asks the Add-on's worker to act. *)
    | Misc.Misc_lane_observe | Misc.Misc_lane_act -> known L.Writes_outside unknown
    (* Attaching starts an Add-on worker, detaching stops it. *)
    | Misc.Misc_lane_attach | Misc.Misc_lane_detach -> known L.Writes_outside nothing
    (* The question goes back to a Slack conversation, or to the Keeper's own
       ask queue otherwise ({!Mcp_tool_runtime_ask}): the handler resolves
       where. *)
    | Misc.Misc_ask -> Known { effect_kind = At_handler; writers = nothing }
    | Misc.Misc_sandbox_volume_gc | Misc.Misc_sandbox_volume_choose_again
    | Misc.Misc_sandbox_old_volumes ->
      known L.Runs_code nothing
    | Misc.Misc_candle_gift -> known L.Hands_off nothing
    | Misc.Misc_web_fetch -> web_fetch
    | Misc.Misc_web_search -> web_search
    | Misc.Misc_browser_tabs | Misc.Misc_browser_read -> browser_read
    | Misc.Misc_browser_goto -> browser_goto
    | Misc.Misc_browser_act -> browser_act input
    | Misc.Misc_browser_interact -> browser_interact
    | Misc.Misc_msx operation -> msx operation
    | Misc.Misc_dos_load | Misc.Misc_dos_eject | Misc.Misc_dos_step | Misc.Misc_dos_press
    | Misc.Misc_dos_click | Misc.Misc_dos_type | Misc.Misc_dos_pass
    | Misc.Misc_dos_restore ->
      known L.Writes_outside unknown
    | Misc.Misc_dos_meta | Misc.Misc_dos_inventory | Misc.Misc_dos_screen
    | Misc.Misc_dos_peek ->
      known L.Within unknown
    | Misc.Misc_play_room -> play_room input)
    descriptor.Keeper_tool_descriptor.internal_name
;;

let peer_artifact =
  of_input Keeper_peer_artifact_request.of_json (function
    (* File names that whoever shares the folder chose. *)
    | Keeper_peer_artifact_request.Storage_list
    | Keeper_peer_artifact_request.Host_list (_ : Keeper_host_exchange.location) ->
      known L.Within unknown
    | Keeper_peer_artifact_request.To_host
        { folder = Keeper_host_exchange.Shared { storage = (_ : string); directory = (_ : string list) }
        ; path = (_ : string)
        ; name = (_ : string)
        } ->
      known L.Posts_elsewhere nothing
    | Keeper_peer_artifact_request.To_host
        { folder = Keeper_host_exchange.Private; path = (_ : string); name = (_ : string) }
    | Keeper_peer_artifact_request.From_host
        { folder = (_ : Keeper_host_exchange.location)
        ; path = (_ : string)
        ; name = (_ : string)
        ; digest = (_ : Keeper_peer_artifact_ref.t option)
        }
    | Keeper_peer_artifact_request.Export { path = (_ : string) }
    | Keeper_peer_artifact_request.Attach { path = (_ : string); name = (_ : string) }
    | Keeper_peer_artifact_request.Materialize
        { path = (_ : string); artifact = (_ : Keeper_peer_artifact_ref.t) } ->
      known L.Persists nothing)
;;

let artifact_draft =
  of_input Keeper_artifact_draft.Action.of_json (function
    | Keeper_artifact_draft.Action.Find | Keeper_artifact_draft.Action.Published
    | Keeper_artifact_draft.Action.Look | Keeper_artifact_draft.Action.Read ->
      known L.Within unknown
    (* Opening a published document makes a draft of it. *)
    | Keeper_artifact_draft.Action.Open -> known L.Persists unknown
    (* Both answer with the draft's blocks and threads, which others write too. *)
    | Keeper_artifact_draft.Action.Edit -> known L.Persists unknown
    | Keeper_artifact_draft.Action.Discuss -> known L.Hands_off unknown
    | Keeper_artifact_draft.Action.Publish -> known L.Posts_elsewhere nothing)
;;

let artifact_publish input =
  known L.Posts_elsewhere
    (if Keeper_artifact_publish.names_stored_file input then unknown else nothing)
;;
