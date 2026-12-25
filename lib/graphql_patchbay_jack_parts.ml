module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module FC = Patchbay_first_class

type module_kind =
  | Module_keeper
  | Module_group
  | Module_goal
  | Module_tasks
  | Module_verifier
  | Module_fusion
  | Module_board
  | Module_schedule
  | Module_addon
  | Module_tool
  | Module_utility
  | Module_walk
[@@deriving enumerate]

let module_kind_name = function
  | Module_keeper -> "KEEPER"
  | Module_group -> "GROUP"
  | Module_goal -> "GOAL"
  | Module_tasks -> "TASKS"
  | Module_verifier -> "VERIFIER"
  | Module_fusion -> "FUSION"
  | Module_board -> "BOARD"
  | Module_schedule -> "SCHEDULE"
  | Module_addon -> "ADDON"
  | Module_tool -> "TOOL"
  | Module_utility -> "UTILITY"
  | Module_walk -> "WALK"

let module_kind_of_addr : FC.module_addr -> module_kind = function
  | FC.Mod_keeper _ -> Module_keeper
  | FC.Mod_group _ -> Module_group
  | FC.Mod_goal _ -> Module_goal
  | FC.Mod_tasks -> Module_tasks
  | FC.Mod_verifier -> Module_verifier
  | FC.Mod_fusion _ -> Module_fusion
  | FC.Mod_board _ -> Module_board
  | FC.Mod_schedule _ -> Module_schedule
  | FC.Mod_addon _ -> Module_addon
  | FC.Mod_tool _ -> Module_tool
  | FC.Mod_utility _ -> Module_utility
  | FC.Mod_walk _ -> Module_walk

let module_name : FC.module_addr -> string option = function
  | FC.Mod_keeper name -> Some name
  | FC.Mod_group slug | FC.Mod_fusion slug | FC.Mod_utility slug
  | FC.Mod_walk slug ->
      Some (FC.slug_to_string slug)
  | FC.Mod_goal (FC.Specific_goal goal_id) -> Some goal_id
  | FC.Mod_goal FC.All_goals -> None
  | FC.Mod_board (FC.Sub_board slug) -> Some (FC.slug_to_string slug)
  | FC.Mod_board FC.All_boards -> None
  | FC.Mod_schedule id -> Some id
  | FC.Mod_tool name -> Some name
  | FC.Mod_addon _ | FC.Mod_tasks | FC.Mod_verifier ->
      None

let addon_ids : FC.module_addr -> (string * string) option = function
  | FC.Mod_addon { run_id; installation_id } -> Some (run_id, installation_id)
  | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
  | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _
  | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
      None

type out_port_kind =
  | Out_all
  | Out_turn_closed
  | Out_approval_requested
  | Out_approval_approved
  | Out_approval_rejected
  | Out_task_submitted
  | Out_task_created
  | Out_task_claimed
  | Out_task_started
  | Out_task_done
  | Out_task_cancelled
  | Out_verdict_approved
  | Out_verdict_rejected
  | Out_verdict_stopped
  | Out_group_all_idle
  | Out_goal_phase_changed
  | Out_goal_executing
  | Out_goal_verifying
  | Out_goal_awaiting_confirmation
  | Out_goal_completed
  | Out_goal_blocked
  | Out_goal_paused
  | Out_goal_dropped
  | Out_goal_criterion_reviewed
  | Out_fusion_settled
  | Out_fusion_degraded
  | Out_board_post_published
  | Out_board_comment_published
  | Out_board_upvoted
  | Out_schedule_tick
  | Out_addon_output
  | Out_addon_action_completed
  | Out_tool_called
  | Out_tool_succeeded
  | Out_tool_failed
  | Out_utility_fire
  | Out_switch_branch
  | Out_walk_answered
  | Out_walk_blocked
  | Out_walk_failed
  | Out_check_passed
  | Out_check_failed
  | Out_check_stopped
  | Out_check_invalid
  | Out_connector_message
  | Out_owner_mention
  | Out_connector_answer
  | Out_tool_input
[@@deriving enumerate]

let out_port_kind_name = function
  | Out_all -> "ALL"
  | Out_turn_closed -> "TURN_CLOSED"
  | Out_approval_requested -> "APPROVAL_REQUESTED"
  | Out_approval_approved -> "APPROVAL_APPROVED"
  | Out_approval_rejected -> "APPROVAL_REJECTED"
  | Out_task_submitted -> "TASK_SUBMITTED"
  | Out_task_created -> "TASK_CREATED"
  | Out_task_claimed -> "TASK_CLAIMED"
  | Out_task_started -> "TASK_STARTED"
  | Out_task_done -> "TASK_DONE"
  | Out_task_cancelled -> "TASK_CANCELLED"
  | Out_verdict_approved -> "VERDICT_APPROVED"
  | Out_verdict_rejected -> "VERDICT_REJECTED"
  | Out_verdict_stopped -> "VERDICT_STOPPED"
  | Out_group_all_idle -> "GROUP_ALL_IDLE"
  | Out_goal_phase_changed -> "GOAL_PHASE_CHANGED"
  | Out_goal_executing -> "GOAL_EXECUTING"
  | Out_goal_verifying -> "GOAL_VERIFYING"
  | Out_goal_awaiting_confirmation -> "GOAL_AWAITING_CONFIRMATION"
  | Out_goal_completed -> "GOAL_COMPLETED"
  | Out_goal_blocked -> "GOAL_BLOCKED"
  | Out_goal_paused -> "GOAL_PAUSED"
  | Out_goal_dropped -> "GOAL_DROPPED"
  | Out_goal_criterion_reviewed -> "GOAL_CRITERION_REVIEWED"
  | Out_fusion_settled -> "FUSION_SETTLED"
  | Out_fusion_degraded -> "FUSION_DEGRADED"
  | Out_board_post_published -> "BOARD_POST_PUBLISHED"
  | Out_board_comment_published -> "BOARD_COMMENT_PUBLISHED"
  | Out_board_upvoted -> "BOARD_UPVOTED"
  | Out_schedule_tick -> "SCHEDULE_TICK"
  | Out_addon_output -> "ADDON_OUTPUT"
  | Out_addon_action_completed -> "ADDON_ACTION_COMPLETED"
  | Out_tool_called -> "TOOL_CALLED"
  | Out_tool_succeeded -> "TOOL_SUCCEEDED"
  | Out_tool_failed -> "TOOL_FAILED"
  | Out_utility_fire -> "UTILITY_FIRE"
  | Out_switch_branch -> "SWITCH_BRANCH"
  | Out_walk_answered -> "WALK_ANSWERED"
  | Out_walk_blocked -> "WALK_BLOCKED"
  | Out_walk_failed -> "WALK_FAILED"
  | Out_check_passed -> "CHECK_PASSED"
  | Out_check_failed -> "CHECK_FAILED"
  | Out_check_stopped -> "CHECK_STOPPED"
  | Out_check_invalid -> "CHECK_INVALID"
  | Out_connector_message -> "CONNECTOR_MESSAGE"
  | Out_owner_mention -> "OWNER_MENTION"
  | Out_connector_answer -> "CONNECTOR_ANSWER"
  | Out_tool_input -> "TOOL_INPUT"

let out_port_kind : FC.out_port -> out_port_kind = function
  | FC.Out_all -> Out_all
  | FC.Out_turn_closed -> Out_turn_closed
  | FC.Out_approval_requested -> Out_approval_requested
  | FC.Out_approval_approved -> Out_approval_approved
  | FC.Out_approval_rejected -> Out_approval_rejected
  | FC.Out_task_submitted -> Out_task_submitted
  | FC.Out_task_created -> Out_task_created
  | FC.Out_task_claimed -> Out_task_claimed
  | FC.Out_task_started -> Out_task_started
  | FC.Out_task_done -> Out_task_done
  | FC.Out_task_cancelled -> Out_task_cancelled
  | FC.Out_verdict_approved -> Out_verdict_approved
  | FC.Out_verdict_rejected -> Out_verdict_rejected
  | FC.Out_verdict_stopped -> Out_verdict_stopped
  | FC.Out_group_all_idle -> Out_group_all_idle
  | FC.Out_goal_phase_changed -> Out_goal_phase_changed
  | FC.Out_goal_executing -> Out_goal_executing
  | FC.Out_goal_verifying -> Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation -> Out_goal_awaiting_confirmation
  | FC.Out_goal_completed -> Out_goal_completed
  | FC.Out_goal_blocked -> Out_goal_blocked
  | FC.Out_goal_paused -> Out_goal_paused
  | FC.Out_goal_dropped -> Out_goal_dropped
  | FC.Out_goal_criterion_reviewed -> Out_goal_criterion_reviewed
  | FC.Out_fusion_settled -> Out_fusion_settled
  | FC.Out_fusion_degraded -> Out_fusion_degraded
  | FC.Out_board_post_published -> Out_board_post_published
  | FC.Out_board_comment_published -> Out_board_comment_published
  | FC.Out_board_upvoted -> Out_board_upvoted
  | FC.Out_schedule_tick -> Out_schedule_tick
  | FC.Out_addon_output _ -> Out_addon_output
  | FC.Out_addon_action_completed _ -> Out_addon_action_completed
  | FC.Out_tool_called -> Out_tool_called
  | FC.Out_tool_succeeded -> Out_tool_succeeded
  | FC.Out_tool_failed -> Out_tool_failed
  | FC.Out_utility_fire -> Out_utility_fire
  | FC.Out_switch_branch _ -> Out_switch_branch
  | FC.Out_walk_answered -> Out_walk_answered
  | FC.Out_walk_blocked -> Out_walk_blocked
  | FC.Out_walk_failed -> Out_walk_failed
  | FC.Out_check_passed -> Out_check_passed
  | FC.Out_check_failed -> Out_check_failed
  | FC.Out_check_stopped -> Out_check_stopped
  | FC.Out_check_invalid -> Out_check_invalid
  | FC.Out_connector_message -> Out_connector_message
  | FC.Out_owner_mention -> Out_owner_mention
  | FC.Out_connector_answer _ -> Out_connector_answer
  | FC.Out_tool_input _ -> Out_tool_input

let out_port_argument : FC.out_port -> string option = function
  | FC.Out_addon_output output_id -> Some output_id
  | FC.Out_addon_action_completed action_id -> Some action_id
  | FC.Out_switch_branch branch -> Some branch
  | FC.Out_all | FC.Out_turn_closed | FC.Out_approval_requested
  | FC.Out_approval_approved | FC.Out_approval_rejected
  | FC.Out_task_submitted
  | FC.Out_task_created | FC.Out_task_claimed | FC.Out_task_started
  | FC.Out_task_done | FC.Out_task_cancelled | FC.Out_verdict_approved
  | FC.Out_verdict_rejected | FC.Out_verdict_stopped
  | FC.Out_group_all_idle | FC.Out_goal_phase_changed
  | FC.Out_goal_executing | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation | FC.Out_goal_completed
  | FC.Out_goal_blocked | FC.Out_goal_paused | FC.Out_goal_dropped
  | FC.Out_goal_criterion_reviewed | FC.Out_fusion_settled
  | FC.Out_fusion_degraded | FC.Out_board_post_published
  | FC.Out_board_comment_published | FC.Out_board_upvoted | FC.Out_schedule_tick
  | FC.Out_tool_called
  | FC.Out_tool_succeeded | FC.Out_tool_failed | FC.Out_utility_fire
  | FC.Out_walk_answered | FC.Out_walk_blocked | FC.Out_walk_failed
  | FC.Out_check_passed | FC.Out_check_failed | FC.Out_check_stopped
  | FC.Out_check_invalid | FC.Out_connector_message | FC.Out_owner_mention
  | FC.Out_connector_answer _ | FC.Out_tool_input _ ->
      None

type in_port_kind =
  | In_keeper_inbox
  | In_group_dispatch_one
  | In_group_route_owner
  | In_group_broadcast
  | In_group_quorum
  | In_fusion_deliberate
  | In_addon_refresh
  | In_addon_act
  | In_utility_trigger
  | In_walk_run
  | In_connector_turn
  | In_connector_reply
  | In_tool_run
[@@deriving enumerate]

let in_port_kind_name = function
  | In_keeper_inbox -> "KEEPER_INBOX"
  | In_group_dispatch_one -> "GROUP_DISPATCH_ONE"
  | In_group_route_owner -> "GROUP_ROUTE_OWNER"
  | In_group_broadcast -> "GROUP_BROADCAST"
  | In_group_quorum -> "GROUP_QUORUM"
  | In_fusion_deliberate -> "FUSION_DELIBERATE"
  | In_addon_refresh -> "ADDON_REFRESH"
  | In_addon_act -> "ADDON_ACT"
  | In_utility_trigger -> "UTILITY_TRIGGER"
  | In_walk_run -> "WALK_RUN"
  | In_connector_turn -> "CONNECTOR_TURN"
  | In_connector_reply -> "CONNECTOR_REPLY"
  | In_tool_run -> "TOOL_RUN"

let in_port_kind : FC.in_port -> in_port_kind = function
  | FC.In_keeper_inbox -> In_keeper_inbox
  | FC.In_group_dispatch_one -> In_group_dispatch_one
  | FC.In_group_route_owner -> In_group_route_owner
  | FC.In_group_broadcast -> In_group_broadcast
  | FC.In_group_quorum _ -> In_group_quorum
  | FC.In_fusion_deliberate -> In_fusion_deliberate
  | FC.In_addon_refresh -> In_addon_refresh
  | FC.In_addon_act _ -> In_addon_act
  | FC.In_utility_trigger -> In_utility_trigger
  | FC.In_walk_run -> In_walk_run
  | FC.In_connector_turn -> In_connector_turn
  | FC.In_connector_reply -> In_connector_reply
  | FC.In_tool_run -> In_tool_run

let in_port_argument : FC.in_port -> string option = function
  | FC.In_addon_act action_id -> Some action_id
  | FC.In_keeper_inbox | FC.In_group_dispatch_one | FC.In_group_route_owner
  | FC.In_group_broadcast | FC.In_group_quorum _ | FC.In_fusion_deliberate
  | FC.In_addon_refresh | FC.In_utility_trigger | FC.In_walk_run
  | FC.In_connector_turn | FC.In_connector_reply | FC.In_tool_run ->
      None

let in_port_quorum : FC.in_port -> int option = function
  | FC.In_group_quorum required -> Some required
  | FC.In_keeper_inbox | FC.In_group_dispatch_one | FC.In_group_route_owner
  | FC.In_group_broadcast | FC.In_fusion_deliberate | FC.In_addon_refresh
  | FC.In_addon_act _ | FC.In_utility_trigger | FC.In_walk_run
  | FC.In_connector_turn | FC.In_connector_reply | FC.In_tool_run ->
      None

type 'ctx types = {
  module_kind_typ : ('ctx, module_kind option) Schema.typ;
  out_jack_parts_typ : ('ctx, FC.out_jack option) Schema.typ;
  in_jack_parts_typ : ('ctx, FC.in_jack option) Schema.typ;
}

let enum_of ~name ~value_name values =
  Schema.enum name
    ~values:
      (List.map (fun v -> Schema.enum_value (value_name v) ~value:v) values)

let make_types () =
  let module_kind_typ =
    enum_of ~name:"PatchbayModuleKind" ~value_name:module_kind_name
      all_of_module_kind
  in
  let out_port_typ =
    enum_of ~name:"PatchbayOutPort" ~value_name:out_port_kind_name
      all_of_out_port_kind
  in
  let in_port_typ =
    enum_of ~name:"PatchbayInPort" ~value_name:in_port_kind_name
      all_of_in_port_kind
  in
  let module_addr_typ =
    Schema.obj "PatchbayModuleAddr"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null module_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ addr -> module_kind_of_addr addr)
        ; Schema.field "address"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ addr -> FC.module_addr_to_string addr)
        ; Schema.field "name" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ addr -> module_name addr)
        ; Schema.field "runId" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ addr -> Option.map fst (addon_ids addr))
        ; Schema.field "installationId" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ addr -> Option.map snd (addon_ids addr))
        ]
  in
  let out_jack_parts_typ =
    Schema.obj "PatchbayOutJackParts"
      ~fields:
        [ Schema.field "module"
            ~typ:(Schema.non_null module_addr_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (j : FC.out_jack) -> j.FC.owner)
        ; Schema.field "port"
            ~typ:(Schema.non_null out_port_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (j : FC.out_jack) -> out_port_kind j.FC.port)
        ; Schema.field "argument" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (j : FC.out_jack) -> out_port_argument j.FC.port)
        ]
  in
  let in_jack_parts_typ =
    Schema.obj "PatchbayInJackParts"
      ~fields:
        [ Schema.field "module"
            ~typ:(Schema.non_null module_addr_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (j : FC.in_jack) -> j.FC.target)
        ; Schema.field "port"
            ~typ:(Schema.non_null in_port_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (j : FC.in_jack) -> in_port_kind j.FC.port)
        ; Schema.field "argument" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (j : FC.in_jack) -> in_port_argument j.FC.port)
        ; Schema.field "quorum" ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (j : FC.in_jack) -> in_port_quorum j.FC.port)
        ]
  in
  { module_kind_typ; out_jack_parts_typ; in_jack_parts_typ }
