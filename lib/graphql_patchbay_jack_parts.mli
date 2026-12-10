(** A patchbay jack's parts as the GraphQL schema shows them: the module, the
    port, and the port's argument.

    Every value here is read from a jack the grammar ({!Patchbay_first_class})
    already parsed. Nothing here reads a jack string, so a reader of the schema
    gets the server's own parse and never splits [fromJack] or [toJack] again.

    The enums are payload-free closed sums with [[@@deriving enumerate]]
    because [graphql] 0.14.0 compares enum values with [==]. A port that
    carries a value ([out.<output>], [out.action_completed:<id>],
    [out.branch:<name>], [in.act:<id>], [in.slot:<name>], [in.quorum:<n>])
    shows it in a field of its own.

    @stability Evolving *)

type module_kind =
  | Module_keeper
  | Module_group
  | Module_goal
  | Module_tasks
  | Module_verifier
  | Module_fusion
  | Module_board
  | Module_schedule
  | Module_connector
  | Module_addon
  | Module_tool
  | Module_artifacts
  | Module_candle
  | Module_utility
[@@deriving enumerate]

val module_kind_name : module_kind -> string
val module_kind_of_addr : Patchbay_first_class.module_addr -> module_kind

val module_name : Patchbay_first_class.module_addr -> string option
(** The part of the address that names one module: a Keeper's name, a
    group, fusion or utility slug, a Goal id, a board's sub-board, a schedule
    id, a connector kind or a tool name. [None] for a module the address names alone ([domain:tasks],
    [domain:verifier], [domain:artifacts], [domain:candle]), for every Goal
    ([domain:goals]), for every board ([domain:board]) and for an add-on, whose
    two ids are {!addon_ids}. The field is [name], not [id]: Relay keys
    records by an [id] field, and this value is not unique across modules. *)

val addon_ids : Patchbay_first_class.module_addr -> (string * string) option
(** [(run_id, installation_id)] of an add-on; [None] for any other module. *)

type out_port_kind =
  | Out_all
  | Out_turn_closed
  | Out_task_submitted
  | Out_task_created
  | Out_task_claimed
  | Out_task_started
  | Out_task_done
  | Out_task_cancelled
  | Out_verdict_approved
  | Out_verdict_rejected
  | Out_artifact_published
  | Out_group_all_idle
  | Out_stalled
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
  | Out_schedule_completed
  | Out_schedule_failed
  | Out_connector_message_received
  | Out_connector_mention_received
  | Out_addon_output
  | Out_addon_action_completed
  | Out_tool_called
  | Out_tool_succeeded
  | Out_tool_failed
  | Out_candle_payout_recorded
  | Out_utility_fire
  | Out_switch_branch
[@@deriving enumerate]

val out_port_kind_name : out_port_kind -> string
val out_port_kind : Patchbay_first_class.out_port -> out_port_kind

val out_port_argument : Patchbay_first_class.out_port -> string option
(** The add-on output id, the completed action id or the switch branch;
    [None] for a port that carries nothing. *)

type in_port_kind =
  | In_keeper_inbox
  | In_group_dispatch_one
  | In_group_route_owner
  | In_group_broadcast
  | In_group_quorum
  | In_fusion_deliberate
  | In_addon_refresh
  | In_addon_act
  | In_utility_slot
  | In_utility_trigger
[@@deriving enumerate]

val in_port_kind_name : in_port_kind -> string
val in_port_kind : Patchbay_first_class.in_port -> in_port_kind

val in_port_argument : Patchbay_first_class.in_port -> string option
(** The add-on action id or the Join slot; [None] otherwise. *)

val in_port_quorum : Patchbay_first_class.in_port -> int option
(** How many members [in.quorum:<n>] needs; [None] for any other port. *)

type 'ctx types = {
  module_kind_typ : ('ctx, module_kind option) Graphql.Schema.typ;
      (** [PatchbayModuleKind] *)
  out_jack_parts_typ :
    ('ctx, Patchbay_first_class.out_jack option) Graphql.Schema.typ;
      (** [PatchbayOutJackParts] *)
  in_jack_parts_typ :
    ('ctx, Patchbay_first_class.in_jack option) Graphql.Schema.typ;
      (** [PatchbayInJackParts] *)
}

val make_types : unit -> 'ctx types
(** Builds the enums [PatchbayModuleKind], [PatchbayOutPort] and
    [PatchbayInPort] and the objects [PatchbayModuleAddr],
    [PatchbayOutJackParts] and [PatchbayInJackParts]. Call it once per schema:
    each call makes new types with the same names. *)
